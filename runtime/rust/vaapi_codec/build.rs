//! Links FFmpeg and libva and asks the C compiler, with their headers, for what src/ffi needs of them: the places of the members it uses, the
//! sizes of the structures, the values of the constants. FFmpeg's structures differ between its versions, and distributions have several; so
//! this is right for the one that is linked, and a member of another type or a function with other parameters ends the build. Nothing is run:
//! the compiler writes the numbers into its assembly, also for another architecture.

use std::fmt::Write;
use std::path::PathBuf;
use std::process::Command;

const HEADERS: &str = "#include <stddef.h>
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libavutil/hwcontext_vaapi.h>
#include <libavutil/mastering_display_metadata.h>
#include <libavutil/opt.h>
#include <va/va.h>
#include <va/va_drmcommon.h>
#include <va/va_vpp.h>
";

/// Structure, member, its type in C, in Rust.
const MEMBERS: &[[&str; 4]] = &[
    ["AVBufferRef", "data", "uint8_t *", "*mut c_void"],
    ["AVHWDeviceContext", "hwctx", "void *", "*mut AVVAAPIDeviceContext"],
    ["AVVAAPIDeviceContext", "display", "VADisplay", "VADisplay"],
    ["AVHWFramesContext", "format", "enum AVPixelFormat", "i32"],
    ["AVHWFramesContext", "sw_format", "enum AVPixelFormat", "i32"],
    ["AVHWFramesContext", "width", "int", "i32"],
    ["AVHWFramesContext", "height", "int", "i32"],
    ["AVCodecContext", "priv_data", "void *", "*mut c_void"],
    ["AVCodecContext", "bit_rate", "int64_t", "i64"],
    ["AVCodecContext", "rc_max_rate", "int64_t", "i64"],
    ["AVCodecContext", "flags", "int", "i32"],
    ["AVCodecContext", "extradata", "uint8_t *", "*mut u8"],
    ["AVCodecContext", "extradata_size", "int", "i32"],
    ["AVCodecContext", "time_base", "AVRational", "AVRational"],
    ["AVCodecContext", "framerate", "AVRational", "AVRational"],
    ["AVCodecContext", "width", "int", "i32"],
    ["AVCodecContext", "height", "int", "i32"],
    ["AVCodecContext", "has_b_frames", "int", "i32"],
    ["AVCodecContext", "pix_fmt", "enum AVPixelFormat", "i32"],
    ["AVCodecContext", "color_primaries", "enum AVColorPrimaries", "i32"],
    ["AVCodecContext", "color_trc", "enum AVColorTransferCharacteristic", "i32"],
    ["AVCodecContext", "colorspace", "enum AVColorSpace", "i32"],
    ["AVCodecContext", "color_range", "enum AVColorRange", "i32"],
    ["AVCodecContext", "gop_size", "int", "i32"],
    ["AVCodecContext", "max_b_frames", "int", "i32"],
    ["AVCodecContext", "get_format", "enum AVPixelFormat (*)(AVCodecContext *, const enum AVPixelFormat *)", "GetFormat"],
    ["AVCodecContext", "max_pixels", "int64_t", "i64"],
    ["AVCodecContext", "hw_device_ctx", "AVBufferRef *", "*mut AVBufferRef"],
    ["AVCodecContext", "hw_frames_ctx", "AVBufferRef *", "*mut AVBufferRef"],
    ["AVCodecContext", "extra_hw_frames", "int", "i32"],
    ["AVCodecContext", "thread_count", "int", "i32"],
    ["AVCodecContext", "profile", "int", "i32"],
    ["AVCodecContext", "level", "int", "i32"],
    ["AVFrame", "data[0]", "uint8_t *", "*mut u8"],
    ["AVFrame", "data[1]", "uint8_t *", "*mut u8"],
    ["AVFrame", "linesize[0]", "int", "i32"],
    ["AVFrame", "linesize[1]", "int", "i32"],
    ["AVFrame", "data[3]", "uint8_t *", "*mut u8"],
    ["AVFrame", "width", "int", "i32"],
    ["AVFrame", "height", "int", "i32"],
    ["AVFrame", "crop_left", "size_t", "usize"],
    ["AVFrame", "crop_top", "size_t", "usize"],
    ["AVFrame", "format", "int", "i32"],
    ["AVFrame", "pict_type", "enum AVPictureType", "i32"],
    ["AVFrame", "pts", "int64_t", "i64"],
    ["AVFrame", "color_primaries", "enum AVColorPrimaries", "i32"],
    ["AVFrame", "color_trc", "enum AVColorTransferCharacteristic", "i32"],
    ["AVFrame", "colorspace", "enum AVColorSpace", "i32"],
    ["AVFrame", "color_range", "enum AVColorRange", "i32"],
    ["AVFrame", "hw_frames_ctx", "AVBufferRef *", "*mut AVBufferRef"],
    ["AVFrameSideData", "data", "uint8_t *", "*mut c_void"],
    ["AVMasteringDisplayMetadata", "display_primaries", "AVRational[3][2]", "[[AVRational; 2]; 3]"],
    ["AVMasteringDisplayMetadata", "white_point", "AVRational[2]", "[AVRational; 2]"],
    ["AVMasteringDisplayMetadata", "min_luminance", "AVRational", "AVRational"],
    ["AVMasteringDisplayMetadata", "max_luminance", "AVRational", "AVRational"],
    ["AVMasteringDisplayMetadata", "has_primaries", "int", "i32"],
    ["AVMasteringDisplayMetadata", "has_luminance", "int", "i32"],
    ["AVContentLightMetadata", "MaxCLL", "unsigned", "u32"],
    ["AVContentLightMetadata", "MaxFALL", "unsigned", "u32"],
    ["AVPacket", "pts", "int64_t", "i64"],
    ["AVPacket", "data", "uint8_t *", "*mut u8"],
    ["AVPacket", "size", "int", "i32"],
    ["AVPacket", "flags", "int", "i32"],
];

/// libva's structures, which do not change: src/ffi/raw.rs has them as they are, compared by the size and the last member that is used.
const STRUCTURES: &[[&str; 2]] = &[
    ["VASurfaceAttrib", "value.value"],
    ["VAConfigAttrib", "value"],
    ["VARectangle", "height"],
    ["VADRMPRIMESurfaceDescriptor", "layers[3].pitch"],
    ["VAProcPipelineParameterBuffer", "output_region"],
    ["VAEncMiscParameterRateControl", "ICQ_quality_factor"],
    ["VAEncMiscParameterHRD", "buffer_size"],
    ["VAEncMiscParameterFrameRate", "framerate"],
];

const NUMBERS: &[&str] = &[
    "AVERROR_EOF",
    "AVERROR_INVALIDDATA",
    "AVERROR(EAGAIN)",
    "AV_HWDEVICE_TYPE_VAAPI",
    "AV_PIX_FMT_NONE",
    "AV_PIX_FMT_VAAPI",
    "AV_PIX_FMT_NV12",
    "AV_PIX_FMT_P010",
    "AV_PICTURE_TYPE_NONE",
    "AV_PICTURE_TYPE_I",
    "AV_PKT_FLAG_KEY",
    "AV_CODEC_FLAG_GLOBAL_HEADER",
    "AV_FRAME_DATA_MASTERING_DISPLAY_METADATA",
    "AV_FRAME_DATA_CONTENT_LIGHT_LEVEL",
    "VA_STATUS_SUCCESS",
    "VA_INVALID_ID",
    "VA_PROGRESSIVE",
    "VA_FOURCC_NV12",
    "VA_FOURCC_P010",
    "VA_FOURCC_I420",
    "VA_FOURCC_RGBA",
    "VA_FOURCC_RGBX",
    "VA_RT_FORMAT_YUV420",
    "VA_RT_FORMAT_YUV420_10",
    "VA_RT_FORMAT_RGB32",
    "VAProfileNone",
    "VAProfileH264Main",
    "VAProfileH264High",
    "VAProfileHEVCMain",
    "VAProfileHEVCMain10",
    "VAProfileVP9Profile0",
    "VAProfileVP9Profile2",
    "VAProfileAV1Profile0",
    "VAEntrypointVLD",
    "VAEntrypointEncSlice",
    "VAEntrypointEncSliceLP",
    "VAEntrypointVideoProc",
    "VASurfaceAttribMinWidth",
    "VASurfaceAttribMinHeight",
    "VASurfaceAttribMaxWidth",
    "VASurfaceAttribMaxHeight",
    "VASurfaceAttribMemoryType",
    "VASurfaceAttribExternalBufferDescriptor",
    "VA_SURFACE_ATTRIB_SETTABLE",
    "VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2",
    "VAGenericValueTypeInteger",
    "VAGenericValueTypePointer",
    "VAProcPipelineParameterBufferType",
    "VAEncMiscParameterBufferType",
    "VAEncMiscParameterTypeRateControl",
    "VAEncMiscParameterTypeHRD",
    "VAEncMiscParameterTypeFrameRate",
];

/// The functions as src/ffi/raw.rs has them: beside the headers' declarations, which the compiler compares.
const FUNCTIONS: &str = "
int av_hwdevice_ctx_create(AVBufferRef **, enum AVHWDeviceType, const char *, AVDictionary *, int);
AVBufferRef *av_hwframe_ctx_alloc(AVBufferRef *);
int av_hwframe_ctx_init(AVBufferRef *);
int av_hwframe_get_buffer(AVBufferRef *, AVFrame *, int);
int av_hwframe_transfer_data(AVFrame *, const AVFrame *, int);
void av_buffer_unref(AVBufferRef **);
AVFrame *av_frame_alloc(void);
int av_frame_get_buffer(AVFrame *, int);
void av_frame_free(AVFrame **);
AVFrameSideData *av_frame_get_side_data(const AVFrame *, enum AVFrameSideDataType);
int av_opt_set(void *, const char *, const char *, int);
int av_opt_set_int(void *, const char *, int64_t, int);
int av_reduce(int *, int *, int64_t, int64_t, int64_t);
AVPacket *av_packet_alloc(void);
void av_packet_free(AVPacket **);
int av_new_packet(AVPacket *, int);
const AVCodec *avcodec_find_decoder_by_name(const char *);
const AVCodec *avcodec_find_encoder_by_name(const char *);
AVCodecContext *avcodec_alloc_context3(const AVCodec *);
void avcodec_free_context(AVCodecContext **);
int avcodec_open2(AVCodecContext *, const AVCodec *, AVDictionary **);
int avcodec_send_packet(AVCodecContext *, const AVPacket *);
int avcodec_receive_frame(AVCodecContext *, AVFrame *);
int avcodec_send_frame(AVCodecContext *, const AVFrame *);
int avcodec_receive_packet(AVCodecContext *, AVPacket *);
void avcodec_flush_buffers(AVCodecContext *);
const char *vaQueryVendorString(VADisplay);
int vaMaxNumEntrypoints(VADisplay);
VAStatus vaQueryConfigEntrypoints(VADisplay, VAProfile, VAEntrypoint *, int *);
int vaMaxNumConfigAttributes(VADisplay);
VAStatus vaQueryConfigAttributes(VADisplay, VAConfigID, VAProfile *, VAEntrypoint *, VAConfigAttrib *, int *);
VAStatus vaCreateConfig(VADisplay, VAProfile, VAEntrypoint, VAConfigAttrib *, int, VAConfigID *);
VAStatus vaDestroyConfig(VADisplay, VAConfigID);
VAStatus vaQuerySurfaceAttributes(VADisplay, VAConfigID, VASurfaceAttrib *, unsigned int *);
VAStatus vaCreateSurfaces(VADisplay, unsigned int, unsigned int, unsigned int, VASurfaceID *, unsigned int, VASurfaceAttrib *, unsigned int);
VAStatus vaDestroySurfaces(VADisplay, VASurfaceID *, int);
VAStatus vaCreateContext(VADisplay, VAConfigID, int, int, int, VASurfaceID *, int, VAContextID *);
VAStatus vaDestroyContext(VADisplay, VAContextID);
VAStatus vaCreateBuffer(VADisplay, VAContextID, VABufferType, unsigned int, unsigned int, void *, VABufferID *);
VAStatus vaDestroyBuffer(VADisplay, VABufferID);
VAStatus vaBeginPicture(VADisplay, VAContextID, VASurfaceID);
VAStatus vaRenderPicture(VADisplay, VAContextID, VABufferID *, int);
VAStatus vaEndPicture(VADisplay, VAContextID);
VAStatus vaSyncSurface(VADisplay, VASurfaceID);
";

/// cfg(quirk = "NAME") for each file of quirks/ (its README.md): without the file the program is built without it.
fn quirks() {
    println!("cargo:rustc-check-cfg=cfg(quirk, values(any()))");
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../quirks");
    assert!(std::path::Path::new(dir).join("README.md").is_file(), "{dir} is missing: the program would be built without the workarounds, and nobody told");
    for name in std::fs::read_dir(dir).into_iter().flatten().filter_map(|f| f.ok()?.file_name().into_string().ok()) {
        if let Some(name) = name.strip_suffix(".rs") {
            println!("cargo:rustc-cfg=quirk=\"{name}\"");
        }
    }
}

fn main() {
    // (another version of a library is not seen by the times of its files: asked anew each time)
    println!("cargo:rerun-if-changed=always");
    quirks();
    link();
    let mut out = String::new();
    let numbers = ask();
    let mut n = numbers.iter();
    let mut next = || n.next().expect("a number for each question");
    for [structure, member, _, rust] in MEMBERS {
        let name = constant(member);
        writeln!(out, "impl {structure} {{ pub const {name}: Member<{structure}, {rust}> = Member::at({}); }}", next()).unwrap();
    }
    for [structure, member] in STRUCTURES {
        writeln!(out, "const _: () = assert!(size_of::<{structure}>() == {});", next()).unwrap();
        writeln!(out, "const _: () = assert!(std::mem::offset_of!({structure}, {}) == {});", member.split('[').next().unwrap(), next()).unwrap();
    }
    for name in NUMBERS {
        writeln!(out, "pub const {}: i64 = {};", constant(name), next()).unwrap();
    }
    std::fs::write(PathBuf::from(std::env::var_os("OUT_DIR").unwrap()).join("headers.rs"), out).unwrap();
}

/// data[3]: DATA_3
fn constant(name: &str) -> String {
    let words: Vec<&str> = name.split(|c: char| !c.is_ascii_alphanumeric()).filter(|w| !w.is_empty()).collect();
    words.join("_").to_uppercase()
}

/// The command NAME of the environment (CC, PKG_CONFIG), which may have arguments.
fn tool(name: &str, default: &str) -> Command {
    let command = std::env::var(name).ok().filter(|c| !c.trim().is_empty()).unwrap_or(default.into());
    let mut words = command.split_whitespace();
    let mut c = Command::new(words.next().unwrap());
    c.args(words);
    c
}

fn output(command: &mut Command) -> String {
    let out = command.stderr(std::process::Stdio::inherit()).output().unwrap_or_else(|e| panic!("{command:?}: {e}"));
    assert!(out.status.success(), "{command:?}: {}", out.status);
    String::from_utf8(out.stdout).unwrap()
}

/// AHL_FFMPEG=static: FFmpeg's libraries are archives (appimage/sdk.sh), what they need themselves is linked too.
fn pkg_config(what: &str) -> Vec<String> {
    let mut c = tool("PKG_CONFIG", "pkg-config");
    if std::env::var("AHL_FFMPEG").is_ok_and(|v| v == "static") {
        c.arg("--static");
    }
    output(c.args([what, "libavcodec", "libavutil", "libva"])).split_whitespace().map(String::from).collect()
}

fn link() {
    for flag in pkg_config("--libs") {
        match flag.split_at_checked(2) {
            Some(("-L", dir)) => println!("cargo:rustc-link-search=native={dir}"),
            Some(("-l", library)) => println!("cargo:rustc-link-lib={library}"),
            _ => println!("cargo:rustc-link-arg={flag}"),
        }
    }
}

/// The numbers of MEMBERS, STRUCTURES (each a size and a place) and NUMBERS.
fn ask() -> Vec<i64> {
    let mut c = format!("{HEADERS}{FUNCTIONS}#define SAY(n) __asm__ volatile(\".ascii \\\"->%c0 \\\"\" : : \"i\"((int)(n)))\nvoid numbers(void) {{\n");
    for [structure, member, kind, _] in MEMBERS {
        writeln!(c, "_Static_assert(__builtin_types_compatible_p(__typeof__((({structure} *)0)->{member}), {kind}), \"{structure}.{member}\");").unwrap();
        writeln!(c, "SAY(offsetof({structure}, {member}));").unwrap();
    }
    for [structure, member] in STRUCTURES {
        writeln!(c, "SAY(sizeof({structure})); SAY(offsetof({structure}, {}));", member.split('[').next().unwrap()).unwrap();
    }
    for name in NUMBERS {
        writeln!(c, "SAY({name});").unwrap();
    }
    c.push_str("}\n");
    let file = PathBuf::from(std::env::var_os("OUT_DIR").unwrap()).join("headers.c");
    std::fs::write(&file, c).unwrap();
    let assembly = output(tool("CC", "cc").args(pkg_config("--cflags")).args(["-std=gnu11", "-w", "-S", "-o", "-"]).arg(&file));
    let numbers = assembly.lines().filter_map(|l| l.split_once("->")).map(|(_, n)| n.split_whitespace().next().unwrap().parse().unwrap());
    numbers.collect()
}

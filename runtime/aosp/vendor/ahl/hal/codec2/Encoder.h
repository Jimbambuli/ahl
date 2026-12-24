// The hardware encoders of AHL's Codec2 HAL (Encoder.cpp)
#pragma once

#include <C2Component.h>
#include <C2Config.h>
#include <util/C2InterfaceHelper.h>

#include <memory>
#include <vector>

namespace ahl::codec2 {

// what a level takes at most: size units (H.264: macroblocks, HEVC: luma samples) per second and per picture, bit/s
struct LevelLimit {
    C2Config::level_t level;
    uint32_t idc;   // as the bitstream has it (level_idc; HEVC's general_level_idc, main tier)
    uint64_t rate, size;
    uint32_t bitrate;
};

struct EncoderKind {
    const char* name;        // c2.ahl.avc.encoder
    const char* mediaType;   // video/avc
    uint32_t kind;           // ahl_vaapi_kind
    // the profiles (the first the default) and levels the component offers, as AOSP's software encoder of the type
    // (c2.android.*.encoder) has them, with H.264's High profile, which VA-API encodes as well
    std::vector<C2Config::profile_t> profiles;
    std::vector<LevelLimit> levels;   // ascending
    C2Config::level_t defaultLevel;
};

// the encoders this HAL has; the store lists those the VA-API helper encodes
const std::vector<EncoderKind>& encoderKinds();
std::shared_ptr<C2Component> createEncoder(const EncoderKind& kind, c2_node_id_t id,
                                           const std::shared_ptr<C2ReflectorHelper>& reflector);
std::shared_ptr<C2ComponentInterface> createEncoderInterface(const EncoderKind& kind, c2_node_id_t id,
                                                             const std::shared_ptr<C2ReflectorHelper>& reflector);

}  // namespace ahl::codec2

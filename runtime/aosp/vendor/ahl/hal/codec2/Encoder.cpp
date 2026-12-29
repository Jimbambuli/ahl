// The c2.ahl.*.encoder components: AOSP's SimpleC2Component with the pictures encoded by the VA-API helper (Vaapi.h). The
// input blocks (gralloc buffers of the device world: from the client's buffers or from an input surface) stay here; the
// helper gets each block's dma-buf and its plane layout as the mapper reports it, copies the picture by the GPU's video
// processor into a picture of FFmpeg's VA-API encoder (converting RGB) and hands back the bitstream, which goes into
// linear blocks of the output pool. The parameters are those of AOSP's software encoder of the type (C2SoftAvcEnc.cpp,
// C2SoftHevcEnc.cpp) that VA-API takes: size, frame rate, bit rate and its mode, profile and level, the sync frame
// interval and a sync frame on request; no B frames (AOSP's software encoders have none by default either), so each
// picture's packet comes out with its work. Each stream (from the start or a flush to the end of the stream) has a session
// of its own: the helper runs every encoder session in a process of its own (rust/vaapi_codec, NAMED DEVIATION there).
#define LOG_TAG "ahl-c2-encoder"
#include "Encoder.h"

#include <C2AllocatorGralloc.h>
#include <C2PlatformSupport.h>
#include <Codec2Mapper.h>
#include <SimpleC2Component.h>
#include <SimpleC2Interface.h>
#include <aidl/android/hardware/graphics/common/PlaneLayoutComponentType.h>
#include <android-C2Buffer.h>
#include <log/log.h>
#include <media/stagefright/foundation/ColorUtils.h>
#include <media/stagefright/foundation/MediaDefs.h>
#include <ui/GraphicBufferMapper.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <memory>

#include "Vaapi.h"

namespace ahl::codec2 {

using namespace android;
using ::aidl::android::hardware::graphics::common::PlaneLayoutComponentType;

namespace {

// the picture sizes the component offers: those the GPU's encoder takes (VaapiControl::encoderLimits: AMD's VCN takes
// H.264 from 128x128, HEVC from 130x128), within 128x128 to 4096x4096; the list
// (media_codecs.xml) has them in both orientations, 4096x2160 blocks at most
constexpr uint32_t kMinSize = 128;
constexpr uint32_t kMaxSize = AHL_VAAPI_MAX_SIZE;
uint32_t even(uint32_t v) { return (v + 1u) & ~1u; }   // the sizes are even (4:2:0)
VaapiControl::Limits sizes(const EncoderKind& kind) {
    VaapiControl::Limits l = {kMinSize, kMinSize, kMaxSize, kMaxSize}, gpu;
    if (VaapiControl::get().encoderLimits(kind.kind, &gpu)) {
        l = {even(std::max(kMinSize, gpu.minWidth)), even(std::max(kMinSize, gpu.minHeight)),
             std::min(kMaxSize, gpu.maxWidth & ~1u), std::min(kMaxSize, gpu.maxHeight & ~1u)};
    }
    return l;
}

class Intf : public SimpleInterface<void>::BaseParams {
public:
    Intf(const std::shared_ptr<C2ReflectorHelper>& helper, const EncoderKind& kind)
        : SimpleInterface<void>::BaseParams(helper, kind.name, C2Component::KIND_ENCODER, C2Component::DOMAIN_VIDEO,
                                            kind.mediaType) {
        noPrivateBuffers();
        noInputReferences();
        noOutputReferences();
        noInputLatency();
        noTimeStretch();
        // the GPU reads the input: gralloc lays a flexible YUV buffer out for a video encoder (NV12)
        addParameter(DefineParam(mUsage, C2_PARAMKEY_INPUT_STREAM_USAGE)
                .withConstValue(new C2StreamUsageTuning::input(
                        0u, (uint64_t)C2MemoryUsage::CPU_READ | C2AndroidMemoryUsage::HW_CODEC_READ))
                .build());
        addParameter(DefineParam(mAttrib, C2_PARAMKEY_COMPONENT_ATTRIBUTES)
                .withConstValue(new C2ComponentAttributesSetting(C2Component::ATTRIB_IS_TEMPORAL))
                .build());
        const VaapiControl::Limits l = sizes(kind);
        addParameter(DefineParam(mSize, C2_PARAMKEY_PICTURE_SIZE)
                .withDefault(new C2StreamPictureSizeInfo::input(0u, 320, 240))
                .withFields({C2F(mSize, width).inRange(l.minWidth, l.maxWidth, 2),
                             C2F(mSize, height).inRange(l.minHeight, l.maxHeight, 2)})
                .withSetter(SizeSetter)
                .build());
        addParameter(DefineParam(mFrameRate, C2_PARAMKEY_FRAME_RATE)
                .withDefault(new C2StreamFrameRateInfo::output(0u, 30.))
                .withFields({C2F(mFrameRate, value).greaterThan(0.)})
                .withSetter(Setter<decltype(*mFrameRate)>::StrictValueWithNoDeps)
                .build());
        addParameter(DefineParam(mBitrateMode, C2_PARAMKEY_BITRATE_MODE)
                .withDefault(new C2StreamBitrateModeTuning::output(0u, C2Config::BITRATE_VARIABLE))
                .withFields({C2F(mBitrateMode, value).oneOf({C2Config::BITRATE_CONST, C2Config::BITRATE_VARIABLE,
                                                             C2Config::BITRATE_IGNORE})})
                .withSetter(Setter<decltype(*mBitrateMode)>::StrictValueWithNoDeps)
                .build());
        addParameter(DefineParam(mBitrate, C2_PARAMKEY_BITRATE)
                .withDefault(new C2StreamBitrateInfo::output(0u, 64000))
                .withFields({C2F(mBitrate, value).inRange(4096, 120000000)})
                .withSetter(BitrateSetter)
                .build());
        addParameter(DefineParam(mProfileLevel, C2_PARAMKEY_PROFILE_LEVEL)
                .withDefault(new C2StreamProfileLevelInfo::output(0u, kind.profiles.front(), kind.defaultLevel))
                .withFields({C2F(mProfileLevel, profile).oneOf(std::vector<uint32_t>(kind.profiles.begin(),
                                                                                       kind.profiles.end())),
                             C2F(mProfileLevel, level).oneOf(levels(kind))})
                .withSetter(kind.kind == AHL_VAAPI_HEVC ? ProfileLevelSetter<AHL_VAAPI_HEVC>
                                                        : ProfileLevelSetter<AHL_VAAPI_AVC>, mSize, mFrameRate, mBitrate)
                .build());
        addParameter(DefineParam(mRequestSync, C2_PARAMKEY_REQUEST_SYNC_FRAME)
                .withDefault(new C2StreamRequestSyncFrameTuning::output(0u, C2_FALSE))
                .withFields({C2F(mRequestSync, value).oneOf({C2_FALSE, C2_TRUE})})
                .withSetter(Setter<decltype(*mRequestSync)>::NonStrictValueWithNoDeps)
                .build());
        addParameter(DefineParam(mSyncFramePeriod, C2_PARAMKEY_SYNC_FRAME_INTERVAL)
                .withDefault(new C2StreamSyncFrameIntervalTuning::output(0u, 1000000))
                .withFields({C2F(mSyncFramePeriod, value).any()})
                .withSetter(Setter<decltype(*mSyncFramePeriod)>::StrictValueWithNoDeps)
                .build());
        // the colour aspects as C2SoftAvcEnc has them: the client's of the input, and those the stream's VUI says
        // (process() sets the matrix and range of an RGB input to what the GPU's conversion makes)
        auto fields = [](auto& p) {
            return std::vector<C2ParamFieldValues>{
                    C2F(p, range).inRange(C2Color::RANGE_UNSPECIFIED, C2Color::RANGE_OTHER),
                    C2F(p, primaries).inRange(C2Color::PRIMARIES_UNSPECIFIED, C2Color::PRIMARIES_OTHER),
                    C2F(p, transfer).inRange(C2Color::TRANSFER_UNSPECIFIED, C2Color::TRANSFER_OTHER),
                    C2F(p, matrix).inRange(C2Color::MATRIX_UNSPECIFIED, C2Color::MATRIX_OTHER)};
        };
        addParameter(DefineParam(mColorAspects, C2_PARAMKEY_COLOR_ASPECTS)
                .withDefault(new C2StreamColorAspectsInfo::input(0u, C2Color::RANGE_UNSPECIFIED,
                        C2Color::PRIMARIES_UNSPECIFIED, C2Color::TRANSFER_UNSPECIFIED, C2Color::MATRIX_UNSPECIFIED))
                .withFields(fields(mColorAspects))
                .withSetter(ColorAspectsSetter)
                .build());
        addParameter(DefineParam(mCodedColorAspects, C2_PARAMKEY_VUI_COLOR_ASPECTS)
                .withDefault(new C2StreamColorAspectsInfo::output(0u, C2Color::RANGE_LIMITED,
                        C2Color::PRIMARIES_UNSPECIFIED, C2Color::TRANSFER_UNSPECIFIED, C2Color::MATRIX_UNSPECIFIED))
                .withFields(fields(mCodedColorAspects))
                .withSetter(CodedColorAspectsSetter, mColorAspects)
                .build());
    }

    static C2R SizeSetter(bool, const C2P<C2StreamPictureSizeInfo::input>& oldMe, C2P<C2StreamPictureSizeInfo::input>& me) {
        C2R res = C2R::Ok();
        if (!me.F(me.v.width).supportsAtAll(me.v.width)) {
            res = res.plus(C2SettingResultBuilder::BadValue(me.F(me.v.width)));
            me.set().width = oldMe.v.width;
        }
        if (!me.F(me.v.height).supportsAtAll(me.v.height)) {
            res = res.plus(C2SettingResultBuilder::BadValue(me.F(me.v.height)));
            me.set().height = oldMe.v.height;
        }
        return res;
    }
    static C2R BitrateSetter(bool, C2P<C2StreamBitrateInfo::output>& me) {
        if (me.v.value <= 4096) me.set().value = 4096;   // as C2SoftAvcEnc
        return C2R::Ok();
    }
    static C2R ColorAspectsSetter(bool, C2P<C2StreamColorAspectsInfo::input>& me) {
        if (me.v.range > C2Color::RANGE_OTHER) me.set().range = C2Color::RANGE_OTHER;
        if (me.v.primaries > C2Color::PRIMARIES_OTHER) me.set().primaries = C2Color::PRIMARIES_OTHER;
        if (me.v.transfer > C2Color::TRANSFER_OTHER) me.set().transfer = C2Color::TRANSFER_OTHER;
        if (me.v.matrix > C2Color::MATRIX_OTHER) me.set().matrix = C2Color::MATRIX_OTHER;
        return C2R::Ok();
    }
    static C2R CodedColorAspectsSetter(bool, C2P<C2StreamColorAspectsInfo::output>& me,
                                       const C2P<C2StreamColorAspectsInfo::input>& client) {
        me.set().range = client.v.range;
        me.set().primaries = client.v.primaries;
        me.set().transfer = client.v.transfer;
        me.set().matrix = client.v.matrix;
        return C2R::Ok();
    }
    static std::vector<uint32_t> levels(const EncoderKind& kind) {
        std::vector<uint32_t> out;
        // offered as C2SoftAvcEnc does, which never writes it either; Codec2InfoBuilder takes the list's last for the highest
        if (kind.kind == AHL_VAAPI_AVC) out.push_back(C2Config::LEVEL_AVC_1B);
        for (const LevelLimit& l : kind.levels) out.push_back(l.level);
        return out;
    }
    // as C2SoftAvcEnc and C2SoftHevcEnc: a level too low for the size, frame rate and bit rate becomes the lowest that takes
    // them, else the highest
    template <uint32_t KIND>
    static C2R ProfileLevelSetter(bool, C2P<C2StreamProfileLevelInfo::output>& me,
                                  const C2P<C2StreamPictureSizeInfo::input>& size,
                                  const C2P<C2StreamFrameRateInfo::output>& frameRate,
                                  const C2P<C2StreamBitrateInfo::output>& bitrate) {
        const EncoderKind& kind = *std::find_if(encoderKinds().begin(), encoderKinds().end(),
                                                [](const EncoderKind& k) { return k.kind == KIND; });
        if (!me.F(me.v.profile).supportsAtAll(me.v.profile)) me.set().profile = kind.profiles.front();
        const uint32_t block = KIND == AHL_VAAPI_HEVC ? 8u : 16u;
        const uint64_t units = uint64_t((size.v.width + block - 1) / block) * ((size.v.height + block - 1) / block) *
                               (KIND == AHL_VAAPI_HEVC ? block * block : 1u);
        auto takes = [&](const LevelLimit& l) {
            return units <= l.size && units * double(frameRate.v.value) <= l.rate && bitrate.v.value <= l.bitrate;
        };
        const auto lowest = std::find_if(kind.levels.begin(), kind.levels.end(), takes);
        const auto asked = std::find_if(kind.levels.begin(), kind.levels.end(),
                                        [&](const LevelLimit& l) { return l.level == me.v.level; });
        if (lowest == kind.levels.end()) me.set().level = kind.levels.back().level;
        else if (asked == kind.levels.end() || asked < lowest) me.set().level = lowest->level;
        return C2R::Ok();
    }

    // the pictures from one sync frame to the next (0: only the first), as C2SoftAvcEnc counts them
    uint32_t syncFramePeriod_l() const {
        if (mSyncFramePeriod->value < 0 || mSyncFramePeriod->value == INT64_MAX) return 0;
        const double period = mSyncFramePeriod->value / 1e6 * mFrameRate->value;
        return (uint32_t)c2_max(c2_min(period + 0.5, double(UINT32_MAX)), 1.);
    }

    std::shared_ptr<C2StreamPictureSizeInfo::input> mSize;
    std::shared_ptr<C2StreamFrameRateInfo::output> mFrameRate;
    std::shared_ptr<C2StreamBitrateModeTuning::output> mBitrateMode;
    std::shared_ptr<C2StreamBitrateInfo::output> mBitrate;
    std::shared_ptr<C2StreamProfileLevelInfo::output> mProfileLevel;
    std::shared_ptr<C2StreamRequestSyncFrameTuning::output> mRequestSync;
    std::shared_ptr<C2StreamColorAspectsInfo::input> mColorAspects;

private:
    std::shared_ptr<C2StreamUsageTuning::input> mUsage;
    std::shared_ptr<C2StreamSyncFrameIntervalTuning::output> mSyncFramePeriod;
    std::shared_ptr<C2StreamColorAspectsInfo::output> mCodedColorAspects;
};

// The dma-buf of an input block and its planes as the helper imports them (VaapiSession::Input): RGBA or RGBX (one plane,
// R, G, B in byte order), NV12 (Y, then Cb and Cr interleaved), planar YUV (Y, Cb, Cr in planes of their own, sent in
// that order whatever their order in memory)
bool inputLayout(const C2ConstGraphicBlock& block, VaapiSession::Input* in) {
    native_handle_t* raw = UnwrapNativeCodec2GrallocHandle(block.handle());
    if (raw == nullptr) return false;
    buffer_handle_t buffer = nullptr;
    GraphicBufferMapper& mapper = GraphicBufferMapper::get();
    bool ok = raw->numFds > 0 && mapper.importBufferNoValidate(raw, &buffer) == OK;
    std::vector<ui::PlaneLayout> planes;
    ok = ok && mapper.getPlaneLayouts(buffer, &planes) == OK;
    // the plane with component t and its bit offset there
    auto find = [&planes](PlaneLayoutComponentType t, int64_t* bits) -> int32_t {
        for (size_t i = 0; i < planes.size(); i++)
            for (const auto& c : planes[i].components)
                if (c.type.value == static_cast<int64_t>(t)) {
                    *bits = c.offsetInBits;
                    return static_cast<int32_t>(i);
                }
        return -1;
    };
    int64_t yb = 0, cbb = 0, crb = 0, rb = 0, gb = 0, bb = 0, ab = 0;
    const int32_t y = ok ? find(PlaneLayoutComponentType::Y, &yb) : -1;
    const int32_t cb = ok ? find(PlaneLayoutComponentType::CB, &cbb) : -1;
    const int32_t cr = ok ? find(PlaneLayoutComponentType::CR, &crb) : -1;
    const int32_t r = ok ? find(PlaneLayoutComponentType::R, &rb) : -1;
    const int32_t g = ok ? find(PlaneLayoutComponentType::G, &gb) : -1;
    const int32_t b = ok ? find(PlaneLayoutComponentType::B, &bb) : -1;
    const int32_t a = ok ? find(PlaneLayoutComponentType::A, &ab) : -1;
    std::vector<int32_t> order;
    if (!ok) {
    } else if (r == 0 && g == 0 && b == 0 && planes.size() == 1u && rb == 0 && gb == 8 && bb == 16 &&
               planes[0].sampleIncrementInBits == 32) {
        in->fourcc = a == 0 && ab == 24 ? AHL_VAAPI_FOURCC_ABGR8888 : AHL_VAAPI_FOURCC_XBGR8888;
        order = {0};
    } else if (y >= 0 && cb >= 0 && cb == cr && crb == cbb + 8 && planes[cb].sampleIncrementInBits == 16 &&
               planes[y].sampleIncrementInBits == 8) {
        in->fourcc = AHL_VAAPI_FOURCC_NV12;
        order = {y, cb};
    } else if (y >= 0 && cb >= 0 && cr >= 0 && cb != cr && planes[y].sampleIncrementInBits == 8 &&
               planes[cb].sampleIncrementInBits == 8 && planes[cr].sampleIncrementInBits == 8) {
        in->fourcc = AHL_VAAPI_FOURCC_YUV420;
        order = {y, cb, cr};
    }
    ok = ok && !order.empty();
    if (ok) {
        for (size_t i = 0; i < order.size(); i++) {
            const ui::PlaneLayout& p = planes[order[i]];
            // a plane's components may start inside it (minigbm: every plane in one buffer, offsetInBytes its start)
            in->offset[i] = static_cast<uint32_t>(p.offsetInBytes);
            in->pitch[i] = static_cast<uint32_t>(p.strideInBytes);
        }
        in->fd = dup(raw->data[0]);   // minigbm: every plane in this one buffer; the caller sends and closes the copy
        ok = in->fd >= 0;
    }
    if (buffer != nullptr) mapper.freeBuffer(buffer);
    native_handle_delete(raw);   // non-owning: the block keeps its descriptors
    return ok;
}

class Encoder : public SimpleC2Component {
public:
    Encoder(const EncoderKind& kind, c2_node_id_t id, const std::shared_ptr<Intf>& intf)
        : SimpleC2Component(std::make_shared<SimpleInterface<Intf>>(kind.name, id, intf)), mKind(kind), mIntf(intf) {}

protected:
    c2_status_t onInit() override { return openSession(); }
    c2_status_t onStop() override { return onFlush_sm(); }
    void onReset() override { (void)onFlush_sm(); }
    void onRelease() override { mSession.reset(); }
    c2_status_t onFlush_sm() override {
        mSignalledError = false;
        mSession.reset();   // the next picture starts a new stream in a new session
        return C2_OK;
    }

    void process(const std::unique_ptr<C2Work>& work, const std::shared_ptr<C2BlockPool>& pool) override {
        work->result = C2_OK;
        work->workletsProcessed = 0u;
        work->worklets.front()->output.flags = work->input.flags;
        if (mSignalledError) {
            work->result = C2_BAD_VALUE;
            return;
        }
        const bool eos = (work->input.flags & C2FrameData::FLAG_END_OF_STREAM) != 0;
        const uint64_t index = work->input.ordinal.frameIndex.peeku();
        VaapiSession::Input in;
        uint32_t flags = eos ? AHL_VAAPI_FLAG_EOS : 0u;
        const bool picture = !work->input.buffers.empty() && !work->input.buffers[0]->data().graphicBlocks().empty();
        if (picture) {
            if (!inputLayout(work->input.buffers[0]->data().graphicBlocks().front(), &in)) {
                ALOGE("the input block is no linear NV12, planar YUV or RGBA buffer");
                fail(work, C2_BAD_VALUE);
                return;
            }
            settings(&in, &flags);
        }
        std::vector<VaapiSession::Packet> packets;
        int32_t r = 0;
        const c2_status_t opened = picture && mSession == nullptr ? openSession() : C2_OK;
        if (opened != C2_OK) r = -ENODEV;
        if (r == 0 && mSession != nullptr) r = mSession->encode(picture ? &in : nullptr, index, flags, &packets);
        if (in.fd >= 0) close(in.fd);
        if (eos) mSession.reset();
        if (r != 0) {
            ALOGE("encode: %s", strerror(-r));
            fail(work, opened != C2_OK ? opened : C2_CORRUPTED);
            return;
        }
        for (VaapiSession::Packet& p : packets) {
            if (!output(p, work, pool)) return;
        }
        if (work->workletsProcessed == 0u) {   // no packet of its own: an empty work, the end of the stream
            work->worklets.front()->output.buffers.clear();
            work->worklets.front()->output.ordinal = work->input.ordinal;
            work->workletsProcessed = 1u;
        }
        if (eos) work->worklets.front()->output.flags = C2FrameData::FLAG_END_OF_STREAM;
    }

    c2_status_t drain(uint32_t drainMode, const std::shared_ptr<C2BlockPool>& pool) override {
        if (drainMode == NO_DRAIN) return C2_OK;
        if (drainMode == DRAIN_CHAIN) return C2_OMITTED;
        std::vector<VaapiSession::Packet> packets;
        if (mSession == nullptr) return C2_OK;
        const int32_t r = mSession->encode(nullptr, 0, AHL_VAAPI_FLAG_EOS, &packets);
        mSession.reset();
        if (r != 0) return C2_CORRUPTED;
        for (VaapiSession::Packet& p : packets) {
            if (!output(p, nullptr, pool)) return C2_CORRUPTED;
        }
        return C2_OK;
    }

private:
    // C2_NO_MEMORY with too many encoders: MediaCodec has one of a less important app reclaimed, or tells the app
    c2_status_t openSession() {
        mSession = std::make_unique<VaapiSession>(mKind.kind, true);
        if (mSession->ok()) return C2_OK;
        const int32_t error = mSession->error();
        mSession.reset();
        return error == -ENOSPC ? C2_NO_MEMORY : C2_CORRUPTED;
    }

    void fail(const std::unique_ptr<C2Work>& work, c2_status_t err) {
        mSignalledError = true;
        work->workletsProcessed = 1u;
        work->result = err;
    }

    // the picture's size and the encoder's settings (the helper takes them at a stream's first picture, the bit rate and
    // frame rate with every one), a sync frame on request (cleared once taken, as C2SoftAvcEnc does)
    void settings(VaapiSession::Input* in, uint32_t* flags) {
        Intf::Lock lock = mIntf->lock();
        in->width = mIntf->mSize->width;
        in->height = mIntf->mSize->height;
        in->bitrate = mIntf->mBitrate->value;
        in->rate = mIntf->mBitrateMode->value == C2Config::BITRATE_CONST    ? AHL_VAAPI_RATE_CBR
                   : mIntf->mBitrateMode->value == C2Config::BITRATE_IGNORE ? AHL_VAAPI_RATE_CQP
                                                                            : AHL_VAAPI_RATE_VBR;
        in->gop = mIntf->syncFramePeriod_l();
        in->rateNum = static_cast<uint32_t>(std::lround(mIntf->mFrameRate->value * 1000.));
        in->rateDen = 1000u;
        in->profile = profileIdc(mIntf->mProfileLevel->profile);
        for (const LevelLimit& l : mKind.levels)
            if (l.level == mIntf->mProfileLevel->level) in->level = l.idc;
        // the VUI's colour description: the client's aspects; for an RGB input the GPU's video processor converts with
        // the BT.709 matrix to limited range (Mesa's postproc.c, whatever is asked), so the stream says that
        C2StreamColorAspectsInfo::input coded(0u, mIntf->mColorAspects->range, mIntf->mColorAspects->primaries,
                                               mIntf->mColorAspects->transfer, mIntf->mColorAspects->matrix);
        if (in->fourcc == AHL_VAAPI_FOURCC_ABGR8888 || in->fourcc == AHL_VAAPI_FOURCC_XBGR8888) {
            coded.matrix = C2Color::MATRIX_BT709;
            coded.range = C2Color::RANGE_LIMITED;
        }
        ColorAspects sf;
        if (!C2Mapper::map(coded.primaries, &sf.mPrimaries)) sf.mPrimaries = ColorAspects::PrimariesUnspecified;
        if (!C2Mapper::map(coded.range, &sf.mRange)) sf.mRange = ColorAspects::RangeUnspecified;
        if (!C2Mapper::map(coded.matrix, &sf.mMatrixCoeffs)) sf.mMatrixCoeffs = ColorAspects::MatrixUnspecified;
        if (!C2Mapper::map(coded.transfer, &sf.mTransfer)) sf.mTransfer = ColorAspects::TransferUnspecified;
        int32_t primaries, transfer, matrix;
        bool full;
        ColorUtils::convertCodecColorAspectsToIsoAspects(sf, &primaries, &transfer, &matrix, &full);
        in->colour = {static_cast<uint8_t>(primaries), static_cast<uint8_t>(transfer), static_cast<uint8_t>(matrix),
                      static_cast<uint8_t>(sf.mRange == ColorAspects::RangeUnspecified ? 0 : full ? 2 : 1)};
        if (mIntf->mRequestSync->value) {
            *flags |= AHL_VAAPI_FLAG_SYNC;
            C2StreamRequestSyncFrameTuning::output clear(0u, C2_FALSE);
            std::vector<std::unique_ptr<C2SettingResult>> failures;
            lock.unlock();
            mIntf->config({&clear}, C2_MAY_BLOCK, &failures);
        }
    }

    // the profile's profile_idc (H.264: 66 constrained baseline, 77 main, 100 high; HEVC: 1 main)
    static uint32_t profileIdc(C2Config::profile_t profile) {
        switch (profile) {
            case C2Config::PROFILE_AVC_HIGH: return 100u;
            case C2Config::PROFILE_AVC_MAIN: return 77u;
            case C2Config::PROFILE_HEVC_MAIN: return 1u;
            default: return 66u;   // AOSP's baseline encoders write constrained baseline streams
        }
    }

    // a packet: the headers as the codec specific data of the work, else a buffer to the work of its picture
    bool output(VaapiSession::Packet& p, const std::unique_ptr<C2Work>& work, const std::shared_ptr<C2BlockPool>& pool) {
        if (p.flags & AHL_VAAPI_FLAG_PACKET_CONFIG) {
            std::unique_ptr<C2StreamInitDataInfo::output> csd = C2StreamInitDataInfo::output::AllocUnique(p.data.size(), 0u);
            if (!csd) {
                if (work) fail(work, C2_NO_MEMORY);
                return false;
            }
            memcpy(csd->m.value, p.data.data(), p.data.size());
            if (work) work->worklets.front()->output.configUpdate.push_back(std::move(csd));
            return true;
        }
        std::shared_ptr<C2LinearBlock> block;
        const C2MemoryUsage usage = {C2MemoryUsage::CPU_READ, C2MemoryUsage::CPU_WRITE};
        c2_status_t err = pool->fetchLinearBlock(static_cast<uint32_t>(p.data.size()), usage, &block);
        if (err == C2_OK) {
            C2WriteView view = block->map().get();
            err = view.error();
            if (err == C2_OK) memcpy(view.data(), p.data.data(), p.data.size());
        }
        if (err != C2_OK) {
            ALOGE("output block of %zu bytes: %d", p.data.size(), err);
            if (work) fail(work, err);
            return false;
        }
        std::shared_ptr<C2Buffer> buffer = createLinearBuffer(block, 0, static_cast<uint32_t>(p.data.size()));
        if (p.flags & AHL_VAAPI_FLAG_PACKET_KEY)
            buffer->setInfo(std::make_shared<C2StreamPictureTypeMaskInfo::output>(0u, C2Config::SYNC_FRAME));
        auto fill = [buffer](const std::unique_ptr<C2Work>& w) {
            w->worklets.front()->output.flags = (C2FrameData::flags_t)0;
            w->worklets.front()->output.buffers.clear();
            w->worklets.front()->output.buffers.push_back(buffer);
            w->worklets.front()->output.ordinal = w->input.ordinal;
            w->workletsProcessed = 1u;
        };
        if (work && work->input.ordinal.frameIndex.peeku() == p.tag) fill(work);
        else finish(p.tag, fill);
        return true;
    }

    const EncoderKind& mKind;
    const std::shared_ptr<Intf> mIntf;
    std::unique_ptr<VaapiSession> mSession;
    bool mSignalledError = false;
};

}  // namespace

const std::vector<EncoderKind>& encoderKinds() {
    using C = C2Config;
    static const std::vector<EncoderKind> kinds = {
            {"c2.ahl.avc.encoder", MEDIA_MIMETYPE_VIDEO_AVC, AHL_VAAPI_AVC,   // C2SoftAvcEnc.cpp, and High
             {C::PROFILE_AVC_CONSTRAINED_BASELINE, C::PROFILE_AVC_BASELINE, C::PROFILE_AVC_MAIN, C::PROFILE_AVC_HIGH},
             {{C::LEVEL_AVC_1, 10, 1485, 99, 64000}, {C::LEVEL_AVC_1_1, 11, 3000, 396, 192000},
              {C::LEVEL_AVC_1_2, 12, 6000, 396, 384000}, {C::LEVEL_AVC_1_3, 13, 11880, 396, 768000},
              {C::LEVEL_AVC_2, 20, 11880, 396, 2000000}, {C::LEVEL_AVC_2_1, 21, 19800, 792, 4000000},
              {C::LEVEL_AVC_2_2, 22, 20250, 1620, 4000000}, {C::LEVEL_AVC_3, 30, 40500, 1620, 10000000},
              {C::LEVEL_AVC_3_1, 31, 108000, 3600, 14000000}, {C::LEVEL_AVC_3_2, 32, 216000, 5120, 20000000},
              {C::LEVEL_AVC_4, 40, 245760, 8192, 20000000}, {C::LEVEL_AVC_4_1, 41, 245760, 8192, 50000000},
              {C::LEVEL_AVC_4_2, 42, 522240, 8704, 50000000}, {C::LEVEL_AVC_5, 50, 589824, 22080, 135000000},
              {C::LEVEL_AVC_5_1, 51, 983040, 36864, 240000000}},
             C::LEVEL_AVC_4_1},
            {"c2.ahl.hevc.encoder", MEDIA_MIMETYPE_VIDEO_HEVC, AHL_VAAPI_HEVC,   // C2SoftHevcEnc.cpp
             {C::PROFILE_HEVC_MAIN},
             {{C::LEVEL_HEVC_MAIN_1, 30, 552960, 36864, 128000}, {C::LEVEL_HEVC_MAIN_2, 60, 3686400, 122880, 1500000},
              {C::LEVEL_HEVC_MAIN_2_1, 63, 7372800, 245760, 3000000}, {C::LEVEL_HEVC_MAIN_3, 90, 16588800, 552960, 6000000},
              {C::LEVEL_HEVC_MAIN_3_1, 93, 33177600, 983040, 10000000},
              {C::LEVEL_HEVC_MAIN_4, 120, 66846720, 2228224, 12000000},
              {C::LEVEL_HEVC_MAIN_4_1, 123, 133693440, 2228224, 20000000},
              {C::LEVEL_HEVC_MAIN_5, 150, 267386880, 8912896, 25000000},
              {C::LEVEL_HEVC_MAIN_5_1, 153, 534773760, 8912896, 40000000}},
             C::LEVEL_HEVC_MAIN_5_1},
    };
    return kinds;
}

std::shared_ptr<C2Component> createEncoder(const EncoderKind& kind, c2_node_id_t id,
                                           const std::shared_ptr<C2ReflectorHelper>& reflector) {
    return std::make_shared<Encoder>(kind, id, std::make_shared<Intf>(reflector, kind));
}

std::shared_ptr<C2ComponentInterface> createEncoderInterface(const EncoderKind& kind, c2_node_id_t id,
                                                             const std::shared_ptr<C2ReflectorHelper>& reflector) {
    return std::make_shared<SimpleInterface<Intf>>(kind.name, id, std::make_shared<Intf>(reflector, kind));
}

}  // namespace ahl::codec2

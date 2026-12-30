// The HAL's side of the VA-API helper (protocol ahl_vaapi.h): the control socket the helper handed over at AHL_VAAPI_FD, and
// a session per component.
#pragma once

#include <cstdint>
#include <functional>
#include <mutex>
#include <vector>

#include "ahl_vaapi.h"

namespace ahl::codec2 {

// the control socket: the kinds the GPU decodes and encodes, and sessions
class VaapiControl {
public:
    static VaapiControl& get();
    uint32_t kinds() const { return mKinds; }   // bit mask (1 << ahl_vaapi_kind), 10 bit at AHL_VAAPI_10BIT, encoders at
                                                // AHL_VAAPI_ENCODES
    int32_t open(uint32_t kind, bool encoder);  // a session socket, or -errno (-ENOSPC: too many of them)
    void closed(bool encoder);                  // a session's socket is closed
    // the picture sizes the GPU's encoder of the kind takes (asked once): false if the helper does not say
    struct Limits { uint32_t minWidth, minHeight, maxWidth, maxHeight; };
    bool encoderLimits(uint32_t kind, Limits* out);

private:
    VaapiControl();
    [[noreturn]] static void watch();             // ends this process with the helper
    int32_t ask(ahl_vaapi_msg* m, int32_t* fd);   // with mLock: a request, then its answer in m; 0, -EPIPE or -ETIMEDOUT
    std::mutex mLock;
    uint64_t mTag = 0;
    uint32_t mKinds = 0;
    uint32_t mOpen[2] = {};   // open decoder and encoder sessions
    Limits mLimits[AHL_VAAPI_KINDS] = {};
    bool mLimitsKnown[AHL_VAAPI_KINDS] = {};
};

// one decoder or encoder of the helper. Every call answers -EPIPE once the helper is gone; one that has no answer in time
// answers -ETIMEDOUT, and the session is as gone (the component then fails with C2_CORRUPTED; there is no other codec behind it).
class VaapiSession {
public:
    // a decoded picture; its colour description and HDR metadata as the bitstream has them (ahl_vaapi_msg's FRAME)
    struct Colour {
        uint8_t primaries = 2, transfer = 2, matrix = 2, range = 0;
        bool operator==(const Colour&) const = default;
    };
    struct Picture { uint32_t id, width, height; uint64_t tag; bool tenBit; Colour colour; ahl_vaapi_hdr hdr; };
    // an encoder's input picture (the dma-buf fd, the caller's) and the encoder's settings (ahl_vaapi_msg's ENCODE fields)
    struct Input {
        int32_t fd = -1;
        uint32_t fourcc = 0, width = 0, height = 0;
        uint32_t offset[3] = {}, pitch[3] = {};
        uint32_t bitrate = 0, rate = AHL_VAAPI_RATE_VBR, gop = 0, rateNum = 30, rateDen = 1, profile = 0, level = 0, qp = 0;
        Colour colour;   // what the stream's VUI says
    };
    struct Packet { std::vector<uint8_t> data; uint64_t tag; uint32_t flags; };
    VaapiSession(uint32_t kind, bool encoder);
    ~VaapiSession();
    bool ok() const { return mSock >= 0; }
    int32_t error() const { return mError; }   // why it is not ok: -errno
    // size bytes of data (the end of the stream with eos); the pictures that came out, in output order; delay, where given: the
    // inputs the stream has the decoder hold back, unchanged while that is not known
    int32_t decode(const uint8_t* data, uint32_t size, uint64_t tag, bool eos, std::vector<Picture>* out,
                   uint32_t* delay = nullptr);
    // picture id into the dma-buf fd (NV12, or P010 with p010: offset and pitch of Y and CbCr)
    int32_t output(const Picture& p, int32_t fd, const uint32_t offset[2], const uint32_t pitch[2], bool p010);
    void drop(const Picture& p);
    int32_t flush();
    // an encoder: picture in (none: only flags, e.g. the end of the stream) with tag and flags (AHL_VAAPI_FLAG_EOS, _SYNC);
    // the packets that came out
    int32_t encode(const Input* in, uint64_t tag, uint32_t flags, std::vector<Packet>* out);

private:
    int32_t ensureInput(uint32_t size);
    int32_t receive(ahl_vaapi_msg* m, int32_t* fd);
    const bool mEncoder;
    int32_t mSock = -1;
    int32_t mError = 0;
    int32_t mInput = -1;
    uint8_t* mInputMap = nullptr;
    uint32_t mInputSize = 0;
};

}  // namespace ahl::codec2

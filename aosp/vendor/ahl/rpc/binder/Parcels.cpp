// SPDX-License-Identifier: Apache-2.0
// RPC Parcels usable like the kernel binder's: without a session, sent twice, appended across sessions. Objects keep their
// size, so lengths written into a Parcel stay right.
#define LOG_TAG "libbinder.RpcParcels"

#include "RpcExtension.h"

#include <binder/BpBinder.h>
#include <log/log.h>

#include "RpcState.h"

#include <algorithm>
#include <mutex>

namespace android {

using namespace android::binder::impl;

// Never destroyed: no exit-time destructors in libbinder.
static std::mutex& defaultSessionMutex() {
    static std::mutex* m = new std::mutex;
    return *m;
}
static sp<RpcSession>& defaultSession() {
    static sp<RpcSession>* s = new sp<RpcSession>;
    return *s;
}

static std::atomic<bool> gKernelBinderAbsent = false;

void RpcExtension::kernelBinderAbsent() {
    gKernelBinderAbsent.store(true, std::memory_order_relaxed);
}

void ahl::setDefaultRpcSession(const sp<RpcSession>& session) {
    std::lock_guard<std::mutex> _l(defaultSessionMutex());
    defaultSession() = session;
}

bool RpcExtension::initParcel(Parcel& parcel) {
    std::lock_guard<std::mutex> _l(defaultSessionMutex());
    if (defaultSession() == nullptr && !gKernelBinderAbsent.load(std::memory_order_relaxed)) return false;
    parcel.mVariantFields.emplace<Parcel::RpcFields>(sp<RpcSession>(defaultSession()));
    return true;
}

std::optional<status_t> RpcExtension::flattenBinder(Parcel& parcel, const sp<IBinder>& binder) {
    const auto* rpcFields = parcel.maybeRpcFields();
    if (rpcFields == nullptr) return std::nullopt;
    // No session: the Parcel holds the binder, the session that sends it writes its own address.
    if (rpcFields->mSession == nullptr) return flatten(parcel, binder, binder);
    const sp<IBinder> sent = binderForSession(rpcFields->mSession, binder);
    if (sent == binder) return std::nullopt;
    BBinder* forwarder = sent->localBinder();
    if (forwarder != nullptr) forwarder->setParceled();
    // A forwarder carries the stability of its target.
    return flatten(parcel, sent, forwarder != nullptr ? binder : sent);
}

status_t RpcExtension::flatten(Parcel& parcel, const sp<IBinder>& sent, const sp<IBinder>& stability) {
    using RpcFields = Parcel::RpcFields;
    auto* rpcFields = parcel.maybeRpcFields();
    const size_t pos = parcel.mDataPos;
    if (sent == nullptr) return flattenNull(parcel, pos);
    if (pos > UINT32_MAX) return NO_MEMORY;
    if (status_t status = parcel.writeInt32(RpcFields::TYPE_BINDER); status != OK) return status;
    uint64_t address = reinterpret_cast<uintptr_t>(sent.get());
    if (const sp<RpcSession>& session = rpcFields->mSession; session != nullptr) {
        status_t status = session->state()->onBinderLeaving(*session, sent, &address);
        if (status == DEAD_OBJECT) return flattenNull(parcel, pos);
        if (status != OK) return status;
    }
    if (status_t status = parcel.writeUint64(address); status != OK) return status;
    auto& positions = rpcFields->mObjectPositions;
    positions.insert(std::upper_bound(positions.begin(), positions.end(), pos), pos);
    rpcFields->maybeMakeImpl().mBinders.emplace(pos, sent);
    return parcel.finishFlattenBinder(stability);
}

status_t RpcExtension::flattenNull(Parcel& parcel, size_t pos) {
    parcel.setDataPosition(pos);
    if (status_t status = parcel.writeInt32(Parcel::RpcFields::TYPE_BINDER_NULL); status != OK) return status;
    return parcel.finishFlattenBinder(nullptr);
}

bool RpcExtension::isDataOnly(const Parcel& parcel, size_t offset, size_t len) {
    if (const auto* rpcFields = parcel.maybeRpcFields()) {
        for (uint32_t pos : rpcFields->mObjectPositions) {
            if (pos >= offset && pos < offset + len) return false;
        }
    } else if (const auto* kernelFields = parcel.maybeKernelFields()) {
        for (size_t i = 0; i < kernelFields->mObjectsSize; i++) {
            if (kernelFields->mObjects[i] >= offset && kernelFields->mObjects[i] < offset + len) return false;
        }
    }
    return true;
}

status_t RpcExtension::appendFrom(Parcel& parcel, const Parcel& from, size_t offset, size_t len) {
    using RpcFields = Parcel::RpcFields;
    if (parcel.maybeRpcFields()->mSendState != RpcFields::RpcSendState::NOT_SENT) return BAD_TYPE;
    if (len > INT32_MAX || offset > from.mDataSize || len > from.mDataSize - offset) return BAD_VALUE;
    const size_t savedPos = from.mDataPos;
    auto restorePos = make_scope_guard([&]() { from.mDataPos = savedPos; });
    size_t at = offset;
    for (uint32_t pos : from.maybeRpcFields()->mObjectPositions) {
        if (pos < at || pos >= offset + len) continue;
        if (pos > at) {
            if (status_t st = parcel.appendFrom(&from, at, pos - at); st != OK) return st;
        }
        from.mDataPos = pos;
        int32_t type = 0;
        if (status_t st = from.readRpcObjectType(&type); st != OK) return st;
        from.mDataPos = pos;
        if (type == RpcFields::TYPE_BINDER) {
            sp<IBinder> b;
            if (status_t st = from.unflattenBinder(&b); st != OK) return st;
            if (status_t st = parcel.flattenBinder(b); st != OK) return st;
        } else if (type == RpcFields::TYPE_NATIVE_FILE_DESCRIPTOR) {
            int fd = from.readFileDescriptor();
            if (fd < 0) return BAD_VALUE;
            if (status_t st = parcel.writeDupFileDescriptor(fd); st != OK) return st;
        } else {
            return BAD_TYPE;
        }
        at = from.mDataPos;
    }
    return at < offset + len ? parcel.appendFrom(&from, at, offset + len - at) : OK;
}

status_t RpcExtension::hasBinders(const Parcel& parcel, size_t offset, size_t limit, bool* result) {
    using RpcFields = Parcel::RpcFields;
    for (uint32_t pos : parcel.maybeRpcFields()->mObjectPositions) {
        if (offset <= pos && pos + sizeof(RpcFields::ObjectType) + sizeof(uint64_t) <= limit &&
            *reinterpret_cast<const RpcFields::ObjectType*>(parcel.mData + pos) == RpcFields::TYPE_BINDER) {
            *result = true;
            break;
        }
    }
    return NO_ERROR;
}

status_t RpcExtension::craftParcel(RpcSession& session, const Parcel& data, Parcel* crafted, const Parcel** sent) {
    *sent = &data;
    if (const auto* rpcFields = data.maybeRpcFields(); rpcFields != nullptr) {
        if (rpcFields->mSession == &session && rpcFields->mSendState == Parcel::RpcFields::RpcSendState::NOT_SENT) {
            return OK;
        }
    }
    // Kernel objects have another size: lengths written before them would not fit.
    if (const auto* kernelFields = data.maybeKernelFields(); kernelFields != nullptr && kernelFields->mObjectsSize != 0) {
        return OK;
    }
    crafted->markForRpc(sp<RpcSession>::fromExisting(&session));
    if (data.mDeallocZero) crafted->markSensitive();
    *sent = crafted;
    return crafted->appendFrom(&data, 0, data.dataSize());
}

status_t RpcExtension::craftReply(RpcSession& session, Parcel* reply) {
    Parcel crafted;
    const Parcel* sent;
    status_t status = craftParcel(session, *reply, &crafted, &sent);
    if (sent != reply) {
        reply->freeData();
        reply->markForRpc(sp<RpcSession>::fromExisting(&session));
        if (crafted.mDeallocZero) reply->markSensitive();
        if (status == OK) status = reply->appendFrom(&crafted, 0, crafted.dataSize());
    }
    if (status != OK) {
        reply->freeData();
        reply->markForRpc(sp<RpcSession>::fromExisting(&session));
    }
    return status;
}

} // namespace android

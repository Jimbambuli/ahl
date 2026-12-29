// SPDX-License-Identifier: Apache-2.0
// RPC binder in the place of the kernel's: what a process sets up for its sessions. Exported by libbinder.
#pragma once

#include <binder/Common.h>
#include <utils/StrongPointer.h>

#include <stddef.h>
#include <sys/types.h>

namespace android {
class RpcSession;

namespace ahl {
// Connections of a session in each direction: as many for calls with a reply as a kernel binder process has threads, and
// some for oneway calls.
constexpr size_t kReplyConnections = 16;
constexpr size_t kOnewayConnections = 4;
constexpr size_t kConnections = kReplyConnections + kOnewayConnections;
// The client of a Unix domain session adds its connections in steps whenever those of a kind are all in use, up to its
// limits. It starts with one step for incoming and kFirstOutgoingSteps for outgoing ones, so that a second oneway connection
// is there while the server may still handle a oneway call.
constexpr size_t kConnectionStep = kConnections / kOnewayConnections;
constexpr size_t kFirstOutgoingSteps = 2;

// Identity of the peer process, which IPCThreadState::getCallingUid/Pid/Sid return while a call of this session is
// processed. Server sessions on Unix domain sockets start with the peer's SO_PEERCRED and no SELinux context (sid null).
LIBBINDER_EXPORTED void setCallerIdentity(const sp<RpcSession>& session, pid_t pid, uid_t uid, const char* sid = nullptr);
LIBBINDER_EXPORTED bool getCallerIdentity(const sp<RpcSession>& session, pid_t* pid, uid_t* uid, const char** sid = nullptr);

// Transactions on this session may carry a forwarded caller identity. Only for trusted peers.
LIBBINDER_EXPORTED void setTrustForwardedCaller(const sp<RpcSession>& session, bool trust);

// Process-wide: a binder of one session written into a parcel of another session is replaced by a local forwarder, which
// passes each call on with the caller's identity. Off by default.
LIBBINDER_EXPORTED void setForwardForeignBinders(bool enable);

// Process-wide: forwarded calls carry the pid mapper(callerPid, receiverPid), else 0.
LIBBINDER_EXPORTED void setForwardedPidMapper(pid_t (*mapper)(pid_t callerPid, pid_t receiverPid));

// Process-wide: each descriptor sent to a session peer with a caller identity goes as filter returns it: fd, a new
// descriptor or -errno.
LIBBINDER_EXPORTED void setFileDescriptorFilter(int (*filter)(int fd, pid_t receiverPid, uid_t receiverUid, pid_t senderPid,
                                                              uid_t senderUid));

// Parcels created or recycled afterwards are for this session, as after markForRpc. nullptr: no default session again.
LIBBINDER_EXPORTED void setDefaultRpcSession(const sp<RpcSession>& session);
} // namespace ahl
} // namespace android

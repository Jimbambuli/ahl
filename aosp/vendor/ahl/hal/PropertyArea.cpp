// ahl_property_area: makes the system property area of the Android world's native processes at PROP_DIRNAME
// (/dev/__properties__; in its sandbox a directory of the broker, ahl sandbox hal) the way init does at boot
// (system/core/init/property_service.cpp): the property info trie first, then the areas, then the properties. The
// properties come as NAME=VALUE lines on stdin (build.prop syntax: comments, blank lines and import lines skipped; a
// later value of a name replaces an earlier one, as init's load order does).
// The property contexts are the device's (property_contexts of each partition, as init's CreateSerializedPropertyInfo):
// one area file per context. An app reads the areas its SELinux domain may read on a device, its sandbox (ahl sandbox
// appzygote) shows it a view: with "serve VIEWDIR DOMAIN...", VIEWDIR/DOMAIN holds hard links of the files that AOSP's
// compiled policy lets a process of DOMAIN open, read and map (AHL_SELINUX_POLICY, external/selinux userspace-policy), the files the
// kernel lets it read on a device; the property service updates them in place, so a view shows every later value too.
// Each view holds in VIEWDIR/DOMAIN/isolated_app those of its files that an isolated process (isolated_app) reads.
// With the argument "serve" it then stays and is init's property service: it sets properties at run time for the
// processes that share the area, on /dev/socket/PROP_SERVICE_NAME (bionic's PROP_MSG_SETPROP2 protocol,
// system/core/init/property_service.cpp): ro. properties are set once; ctl. messages (ctl.start, ctl.stop, ctl.restart NAME)
// go to the world's init for its native services, the broker (ahl.Hals: /dev/socket/ahl_control, one line NAME=VALUE), from
// a sender AOSP's policy lets send them (init's CheckControlPropertyPerms). Every other property a process outside the
// world's own sandbox sets (a native service, ahl sandbox hal) is checked as init checks it (CheckMacPerms): the policy's
// property_service set of the sender's context on the property's context of the property contexts. The sender's context
// is the one its starter gave it (AHL_SELINUX_CONTEXT, which external/selinux userspace-policy's getcon answers in that process; the
// kernel has no SELinux here, so no getpeercon): a named deviation from init, which asks the kernel. The processes of the
// world's own sandbox (its mount namespace: init's role in ahl world, the broker as system_server and as init's
// service manager ahl.Hals, which sets init.svc.*) set the others unchecked, as before: a named deviation. The world's own
// sandbox and the native services' sandboxes reach this socket; the system's packages another one (below), the shell a third
// one (below), other apps none.
// The sandbox of the system's packages (ahl sandbox appzygote: one for all of them, their processes under one kernel uid) has
// the socket /dev/socket/PROP_SERVICE_NAME_apps at its /dev/socket/PROP_SERVICE_NAME (the phone process, AOSP's TeleService of the uid radio, and the uid system's apps, Settings, set
// properties as on a device). A sender there
// has no context of its own: its environment is not read. Its context is the one seapp_contexts gives its Android uid, which
// the broker knows by its record of the process' fork (ahl.Hals: the control socket's question ahl.context_of, the pid as
// this process sees it, the same pid namespace), and the broker names one for the uids radio (user=radio domain=radio)
// and system (user=system seinfo=platform domain=system_app) alone; every other uid of that sandbox is refused, whatever the policy would let its domain set. Then init's
// checks as above, on that context.
// The shell's sandbox (ahl sandbox am: every process in it is the shell, uid 2000) has the socket /dev/socket/PROP_SERVICE_NAME_shell
// at its /dev/socket/PROP_SERVICE_NAME: its senders have the context seapp_contexts gives
// the shell (user=shell domain=shell), and init's checks as above decide (AOSP's policy: debug.*, log.tag.* ...).
// sys.powerctl (PowerManagerService.lowLevelShutdown/lowLevelReboot, at the end of ShutdownThread) is init's shutdown: the
// property service sets it, answers and ends; the init role (ahl world) then ends the world.
#include <dirent.h>
#include <poll.h>
#include <signal.h>
#include <sys/pidfd.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>
#include <sys/system_properties.h>
#include <sys/_system_properties.h>
#include <selinux/selinux.h>

#include <chrono>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <iostream>
#include <string>
#include <vector>

#include <android-base/file.h>
#include <android-base/strings.h>
#include <property_info_parser/property_info_parser.h>
#include <property_info_serializer/property_info_serializer.h>

namespace {
constexpr const char* kContext = "u:object_r:default_prop:s0";
// init's order (CreateSerializedPropertyInfo); a partition without the file has no properties of its own
constexpr const char* kContextFiles[] = {
        "/system/etc/selinux/plat_property_contexts", "/system_ext/etc/selinux/system_ext_property_contexts",
        "/vendor/etc/selinux/vendor_property_contexts", "/product/etc/selinux/product_property_contexts",
        "/odm/etc/selinux/odm_property_contexts"};

int32_t fail(const std::string& what) {
    std::cerr << "ahl_property_area: " << what << std::endl;
    return 1;
}

// «Verbose logs» (the setting logs of AHL Settings, ahl.AppConfig): ahl.logs, before it is set AHL_LOGS (ahl world)
bool verbose() {
    char v[PROP_VALUE_MAX] = "";
    if (__system_property_get("ahl.logs", v) <= 0) { const char* e = getenv("AHL_LOGS"); return e != nullptr && strcmp(e, "verbose") == 0; }
    return strcmp(v, "verbose") == 0;
}

// libselinux' messages: its decisions (avc) and notes only in verbose logs
int selinuxLog(int type, const char* fmt, ...) {
    if ((type == SELINUX_AVC || type == SELINUX_INFO) && !verbose()) return 0;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    return 0;
}

using Clock = std::chrono::steady_clock;
constexpr std::chrono::milliseconds kRequestTimeout{2000};   // init's kDefaultSocketTimeout, for a whole request

bool readFully(int32_t fd, void* buf, size_t n, Clock::time_point deadline) {
    char* p = static_cast<char*>(buf);
    while (n > 0) {
        const auto left = std::chrono::ceil<std::chrono::milliseconds>(deadline - Clock::now()).count();
        pollfd in{fd, POLLIN, 0};
        if (left <= 0 || TEMP_FAILURE_RETRY(poll(&in, 1, static_cast<int32_t>(left))) <= 0) return false;
        const ssize_t r = TEMP_FAILURE_RETRY(recv(fd, p, n, MSG_DONTWAIT));
        if (r <= 0) return false;
        p += r;
        n -= static_cast<size_t>(r);
    }
    return true;
}

bool readString(int32_t fd, std::string* s, Clock::time_point deadline) {
    uint32_t len = 0;
    if (!readFully(fd, &len, sizeof(len), deadline) || len > 64 * 1024) return false;
    s->resize(len);
    return readFully(fd, s->data(), len, deadline);
}

// init's control message (property_service.cpp HandleControlMessage, queued to init's main loop): to the broker, which
// starts and stops the world's native services (ahl.Hals); logged if it does not listen (yet)
void control(const std::string& name, const std::string& value) {
    const std::string path = "/dev/socket/ahl_control", line = name + "=" + value + "\n";
    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    path.copy(addr.sun_path, path.size());
    const int32_t s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    const bool sent = s >= 0 && connect(s, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) == 0 &&
            android::base::WriteFully(s, line.data(), line.size());
    if (s >= 0) close(s);
    if (!sent) std::cerr << "ahl_property_area: control message " << name << "=" << value << " not handled: no broker" << std::endl;
}

const pid_t initRole = getppid();   // ahl world, as this process starts (later its orphans would have another parent in common)

// The parent of the process whose directory in /proc is proc (stat is readable whether it is dumpable or not), -1 if gone
pid_t parentOf(const std::string& proc) {
    std::string stat;
    if (!android::base::ReadFileToString(proc + "/stat", &stat)) return -1;
    const size_t end = stat.rfind(')');   // the command name may hold spaces and brackets
    int32_t ppid = -1;
    return end != std::string::npos && sscanf(stat.c_str() + end + 1, " %*c %d", &ppid) == 1 ? ppid : -1;
}

// The SELinux context of the process at the other end of connection c: AHL_SELINUX_CONTEXT of its environment (above);
// empty if it has none, or if it is gone (with a pidfd of the peer: the process read is still the peer, not one that
// reused its pid). own: the process is one of the world's own sandbox (this process' mount namespace); where that cannot be
// read (a process that is not dumpable, as logd on a user build), a child of the init role (initRole)
std::string sourceContext(int32_t c, ucred* cr, bool* own) {
    *own = false;
    socklen_t n = sizeof(*cr);
    if (getsockopt(c, SOL_SOCKET, SO_PEERCRED, cr, &n) != 0) return "";
    int32_t pidfd = -1;
    n = sizeof(pidfd);
    if (getsockopt(c, SOL_SOCKET, SO_PEERPIDFD, &pidfd, &n) != 0) pidfd = -1;   // a kernel before 6.5: the pid alone
    std::string env, context, mnt, myMnt;
    const std::string proc = "/proc/" + std::to_string(cr->pid);
    const bool read = android::base::ReadFileToString(proc + "/environ", &env);
    bool sameMnt = android::base::Readlink(proc + "/ns/mnt", &mnt) && android::base::Readlink("/proc/self/ns/mnt", &myMnt) &&
            mnt == myMnt;
    if (mnt.empty()) sameMnt = parentOf(proc) == initRole;
    if (pidfd >= 0) {
        if (pidfd_send_signal(pidfd, 0, nullptr, 0) != 0) { env.clear(); sameMnt = false; }
        close(pidfd);
    }
    *own = sameMnt;
    constexpr std::string_view kVar = "AHL_SELINUX_CONTEXT=";
    if (read) for (const std::string& v : android::base::Split(env, std::string(1, '\0'))) {
        if (android::base::StartsWith(v, kVar)) context = v.substr(kVar.size());
    }
    return context;
}

// The context the broker gives the process at the other end of connection c of the socket of the system's packages (above),
// from its answer "UID CONTEXT"; empty where the broker names none ("-") or does not answer, or where the process is gone
// after the answer (with a pidfd of the peer: the pid named no other process meanwhile). uid: the broker's, -1 if none
std::string appContext(int32_t c, ucred* cr, int64_t* uid) {
    *uid = -1;
    socklen_t n = sizeof(*cr);
    if (getsockopt(c, SOL_SOCKET, SO_PEERCRED, cr, &n) != 0 || cr->pid <= 0) return "";
    int32_t pidfd = -1;
    n = sizeof(pidfd);
    if (getsockopt(c, SOL_SOCKET, SO_PEERPIDFD, &pidfd, &n) != 0) pidfd = -1;   // a kernel before 6.5: the pid alone
    const std::string path = "/dev/socket/ahl_control", ask = "ahl.context_of=" + std::to_string(cr->pid) + "\n";
    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    path.copy(addr.sun_path, path.size());
    std::string answer;
    const int32_t s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (s >= 0 && connect(s, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) == 0 &&
            android::base::WriteFully(s, ask.data(), ask.size())) {
        timeval tv{5, 0};   // the broker answers at once; one that does not gives no context
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        char b[128];
        for (ssize_t r; answer.find('\n') == std::string::npos && answer.size() < 256 &&
                        (r = TEMP_FAILURE_RETRY(read(s, b, sizeof(b)))) > 0;)
            answer.append(b, static_cast<size_t>(r));
    }
    if (s >= 0) close(s);
    if (pidfd >= 0) {
        if (pidfd_send_signal(pidfd, 0, nullptr, 0) != 0) answer.clear();
        close(pidfd);
    }
    const std::vector<std::string> f = android::base::Split(android::base::Trim(answer), " ");
    if (f.size() != 2) return "";
    *uid = std::strtoll(f[0].c_str(), nullptr, 10);
    return f[1] == "-" ? "" : f[1];
}

// init's CheckMacPerms: the policy's property_service set of the sender's context on the property's
bool checkMacPerms(const char* target, const std::string& source) {
    return target != nullptr && !source.empty() &&
           selinux_check_access(source.c_str(), target, "property_service", "set", nullptr) == 0;
}

// init's CheckControlPropertyPerms: for ctl.start, ctl.stop and ctl.restart first the legacy name ctl.SERVICE, then
// ACTION$SERVICE, their contexts by the property contexts (property_contexts: ctl. ctl_default_prop, ctl.start$ ...)
bool checkControlPerms(const android::properties::PropertyInfoArea* info, const std::string& name, const std::string& value,
                       const std::string& source) {
    const char* target = nullptr;
    const char* type = nullptr;
    if (name == "ctl.start" || name == "ctl.stop" || name == "ctl.restart") {
        info->GetPropertyInfo(("ctl." + value).c_str(), &target, &type);
        if (checkMacPerms(target, source)) return true;
    }
    info->GetPropertyInfo((name + "$" + value).c_str(), &target, &type);
    return checkMacPerms(target, source);
}

// init's IsLegalPropertyName
bool isLegalName(const std::string& name) {
    if (name.empty() || name.front() == '.' || name.back() == '.') return false;
    char before = 0;
    for (const char c : name) {
        const bool letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
        if (c == '.' ? before == '.' : !letter && c != '_' && c != '-' && c != '@' && c != ':') return false;
        before = c;
    }
    return true;
}

// init's PropertySet: ro. properties only once, others updated or added; a control message for the broker, if the sender may;
// any other property, if the sender may (init's CheckPermissions) or is of the world's own sandbox (own, above)
uint32_t setProperty(const android::properties::PropertyInfoArea* info, const std::string& name, const std::string& value,
                     const std::string& source, bool own, const ucred& cr) {
    if (!isLegalName(name)) return PROP_ERROR_INVALID_NAME;
    if (value.size() >= PROP_VALUE_MAX && !android::base::StartsWith(name, "ro.")) return PROP_ERROR_INVALID_VALUE;
    if (android::base::StartsWith(name, "ctl.")) {
        if (!checkControlPerms(info, name, value, source)) {
            std::cerr << "ahl_property_area: invalid permissions to perform '" << name.substr(4) << "' on '" << value
                      << "' from uid " << cr.uid << " pid " << cr.pid << " (" << (source.empty() ? "no context" : source) << ")" << std::endl;
            return PROP_ERROR_HANDLE_CONTROL_MESSAGE;
        }
        control(name, value);
        return PROP_SUCCESS;
    }
    if (!own) {
        const char* target = nullptr;
        const char* type = nullptr;
        info->GetPropertyInfo(name.c_str(), &target, &type);
        if (!checkMacPerms(target, source)) {
            std::cerr << "ahl_property_area: permission denied to set '" << name << "' (" << (target ? target : "no context")
                      << ") from uid " << cr.uid << " pid " << cr.pid << " (" << (source.empty() ? "no context" : source) << ")" << std::endl;
            return PROP_ERROR_PERMISSION_DENIED;
        }
    }
    const prop_info* pi = __system_property_find(name.c_str());
    if (pi != nullptr) {
        if (android::base::StartsWith(name, "ro.")) return PROP_ERROR_READ_ONLY_PROPERTY;
        __system_property_update(const_cast<prop_info*>(pi), value.c_str(), value.size());
    } else if (__system_property_add(name.c_str(), name.size(), value.c_str(), value.size()) != 0) {
        return PROP_ERROR_SET_FAILED;
    }
    return PROP_SUCCESS;
}

// init's LoadPropertyInfoFromFile (a vendor of Android R or later: prefix or exact entries only)
std::vector<android::properties::PropertyInfoEntry> propertyInfos() {
    std::vector<android::properties::PropertyInfoEntry> infos;
    for (const char* f : kContextFiles) {
        std::string contents;
        if (!android::base::ReadFileToString(f, &contents)) continue;
        std::vector<std::string> errors;
        android::properties::ParsePropertyInfoFile(contents, true, &infos, &errors);
        for (const auto& e : errors) std::cerr << "ahl_property_area: " << f << ": " << e << std::endl;
    }
    return infos;
}

// The label a file of the area has on a device (init's restorecon of /dev/__properties__: file_contexts): its context for a
// context's area, property_info and properties_serial their own
std::string label(const std::string& file) {
    if (file == "property_info" || file == "properties_serial") return "u:object_r:" + file + ":s0";
    return file;
}

// A process of domain d may read area file f (get_prop: open, read, map)
bool mayRead(const std::string& d, const std::string& f) {
    const std::string scon = "u:r:" + d + ":s0", tcon = label(f);
    for (const char* perm : {"open", "read", "map"})
        if (selinux_check_access(scon.c_str(), tcon.c_str(), "file", perm, nullptr) != 0) return false;
    return true;
}

// The domain of an app's isolated processes (seapp_contexts: isolatedComputeApp, whatever the app's own domain)
constexpr const char* kIsolated = "isolated_app";

// Directory view anew (as the area): hard links of the files of PROP_DIRNAME that domain d and every domain of also may read
int32_t makeView(const std::string& view, const std::string& d, const std::vector<std::string>& also) {
    if (DIR* v = opendir(view.c_str())) {
        while (const dirent* e = readdir(v)) if (e->d_name[0] != '.') unlinkat(dirfd(v), e->d_name, 0);
        closedir(v);
    }
    mkdir(view.c_str(), 0755);
    DIR* a = opendir(PROP_DIRNAME);
    if (a == nullptr) return fail("cannot read " + std::string(PROP_DIRNAME));
    uint32_t shown = 0, hidden = 0;
    while (const dirent* e = readdir(a)) {
        if (e->d_name[0] == '.' || e->d_type == DT_DIR) continue;   // the area's files (not the directory isolated_app below)
        const std::string f = e->d_name;
        bool may = mayRead(d, f);
        for (const std::string& o : also) may = may && mayRead(o, f);
        if (!may) { hidden++; continue; }
        if (link((std::string(PROP_DIRNAME) + "/" + f).c_str(), (view + "/" + f).c_str()) != 0) {
            closedir(a);
            return fail("cannot link " + f + " into " + view);
        }
        shown++;
    }
    closedir(a);
    if (verbose()) std::cerr << "ahl_property_area: " << d << (also.empty() ? "" : " (of " + also[0] + ")") << " reads " << shown << " of "
              << shown + hidden << " area files" << std::endl;
    return 0;
}

// Directory dir anew: those of the area's files that the isolated processes of an app of domain d read (d empty: of the
// system's packages, which see the whole area)
int32_t makeIsolatedView(const std::string& dir, const std::string& d) {
    if (DIR* v = opendir(dir.c_str())) {
        while (const dirent* e = readdir(v)) if (e->d_name[0] != '.') unlinkat(dirfd(v), e->d_name, 0);
        closedir(v);
        rmdir(dir.c_str());
    }
    return makeView(dir, kIsolated, d.empty() ? std::vector<std::string>() : std::vector<std::string>{d});
}

// VIEWDIR/DOMAIN for each domain: the area files a process of the domain may read; in it, and in the area itself for the
// system's packages, the directory isolated_app with those of them the app's isolated processes read (they are forked in the
// app's sandbox and drop the others at their start, as bionic does after the zygote's setcon on a device: libahl_d_appzygote
// isolate())
int32_t makeViews(const std::string& dir, const std::vector<std::string>& domains) {
    mkdir(dir.c_str(), 0755);
    if (makeIsolatedView(std::string(PROP_DIRNAME) + "/" + kIsolated, "") != 0) return 1;
    for (const std::string& d : domains) {
        const std::string view = dir + "/" + d;
        if (makeView(view, d, {}) != 0 || makeIsolatedView(view + "/" + kIsolated, d) != 0) return 1;
    }
    return 0;
}

constexpr uid_t kShellUid = 2000;
constexpr const char* kShellContext = "u:r:shell:s0";

// A socket listening at path, -1 if it cannot be made
int32_t listenAt(const std::string& path) {
    const int32_t s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    if (s < 0 || path.size() >= sizeof(addr.sun_path)) return -1;
    path.copy(addr.sun_path, path.size());
    unlink(path.c_str());
    if (bind(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0 || chmod(path.c_str(), 0666) != 0 || listen(s, 8) != 0) {
        close(s);
        return -1;
    }
    if (verbose()) std::cerr << "ahl_property_area: serving " << path << std::endl;
    return s;
}

int32_t serve(const std::string& path, const std::string& trie) {
    const auto* info = reinterpret_cast<const android::properties::PropertyInfoArea*>(trie.data());
    // the system's packages' and the shell's (above)
    const int32_t s = listenAt(path), a = listenAt(path + "_apps"), sh = listenAt(path + "_shell");
    if (s < 0 || a < 0 || sh < 0) return fail("cannot listen on " + path);
    for (;;) {
        pollfd p[3] = {{s, POLLIN, 0}, {a, POLLIN, 0}, {sh, POLLIN, 0}};
        if (TEMP_FAILURE_RETRY(poll(p, 3, -1)) <= 0) continue;
        const bool shell = (p[2].revents & POLLIN) != 0, apps = !shell && (p[0].revents & POLLIN) == 0;
        const int32_t c = TEMP_FAILURE_RETRY(accept4(shell ? sh : apps ? a : s, nullptr, nullptr, SOCK_CLOEXEC));
        if (c < 0) continue;
        uint32_t cmd = 0, result = PROP_ERROR_INVALID_CMD;
        std::string name, value;
        const Clock::time_point deadline = Clock::now() + kRequestTimeout;
        if (readFully(c, &cmd, sizeof(cmd), deadline) && cmd == PROP_MSG_SETPROP2 && readString(c, &name, deadline) &&
                readString(c, &value, deadline)) {
            ucred cr{};
            bool own = false;
            int64_t uid = -1;
            std::string source;
            if (shell) {
                socklen_t n = sizeof(cr);
                getsockopt(c, SOL_SOCKET, SO_PEERCRED, &cr, &n);
                cr.uid = kShellUid;   // its logs name the Android uid, not the sandbox' kernel uid
                source = kShellContext;
            } else source = apps ? appContext(c, &cr, &uid) : sourceContext(c, &cr, &own);
            if (apps && source.empty()) {
                std::cerr << "ahl_property_area: permission denied to set '" << name << "' from uid " << uid << " pid " << cr.pid
                          << " of the system's packages: only the processes of the uids radio and system set properties" << std::endl;
                result = PROP_ERROR_PERMISSION_DENIED;
            } else {
                if (apps) cr.uid = static_cast<uid_t>(uid);   // its logs name the Android uid, not the sandbox' kernel uid
                result = setProperty(info, name, value, source, own, cr);
            }
        }
        if (result != PROP_SUCCESS) std::cerr << "ahl_property_area: " << name << " not set: " << result << std::endl;
        TEMP_FAILURE_RETRY(write(c, &result, sizeof(result)));
        close(c);
        if (result == PROP_SUCCESS && name == "sys.powerctl") {
            if (verbose()) std::cerr << "ahl_property_area: sys.powerctl=" << value << ", ends (init's shutdown)" << std::endl;
            return 0;
        }
    }
}
}  // namespace

int main(int argc, char** argv) {
    signal(SIGPIPE, SIG_IGN);   // as init: a sender may be gone before its answer
    selinux_set_callback(SELINUX_CB_LOG, selinux_callback{.func_log = selinuxLog});
    std::string trie, error;
    if (!android::properties::BuildTrie(propertyInfos(), kContext, "string", &trie, &error)) return fail("property info: " + error);
    // anew each time: the area files are made exclusively (prop_area.cpp: O_EXCL)
    if (DIR* d = opendir(PROP_DIRNAME)) {
        while (const dirent* e = readdir(d)) if (e->d_name[0] != '.') unlinkat(dirfd(d), e->d_name, 0);
        closedir(d);
    }
    mkdir(PROP_DIRNAME, 0711);
    const std::string info = std::string(PROP_DIRNAME) + "/property_info";
    if (!android::base::WriteStringToFile(trie, info) || chmod(info.c_str(), 0444) != 0) return fail("cannot write " + info);
    // its result is also -1 when only the SELinux labels of the files could not be set (system_property_api.cpp); without
    // SELinux in the kernel that is always so. Whether the area is there shows the first property added below.
    // (without SELinux in the kernel bionic notes each file's label not set; in verbose logs only)
    const int32_t err = verbose() ? -1 : dup(STDERR_FILENO);
    if (err >= 0) { const int32_t n = open("/dev/null", O_WRONLY | O_CLOEXEC); dup2(n, STDERR_FILENO); close(n); }
    __system_property_area_init();
    if (err >= 0) { dup2(err, STDERR_FILENO); close(err); }

    uint32_t added = 0;
    for (std::string line; std::getline(std::cin, line);) {
        line = android::base::Trim(line);
        if (line.empty() || line[0] == '#' || android::base::StartsWith(line, "import ")) continue;
        const size_t eq = line.find('=');
        if (eq == std::string::npos) continue;
        const std::string name = android::base::Trim(line.substr(0, eq)), value = android::base::Trim(line.substr(eq + 1));
        const prop_info* pi = __system_property_find(name.c_str());
        const int32_t r = pi != nullptr
                ? __system_property_update(const_cast<prop_info*>(pi), value.c_str(), value.size())
                : __system_property_add(name.c_str(), name.size(), value.c_str(), value.size());
        if (r != 0) return fail("cannot set " + name);
        added++;
    }
    if (verbose()) std::cerr << "ahl_property_area: " << added << " properties in " << PROP_DIRNAME << std::endl;
    if (argc > 2 && makeViews(argv[2], std::vector<std::string>(argv + 3, argv + argc)) != 0) return 1;
    if (argc > 1 && std::string(argv[1]) == "serve") return serve(std::string("/dev/socket/") + PROP_SERVICE_NAME, trie);
    return 0;
}

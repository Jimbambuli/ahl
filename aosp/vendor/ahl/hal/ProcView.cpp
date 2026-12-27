// ahl_proc_view POLICY OUTDIR DOMAIN...: what AOSP's compiled policy lets an app of DOMAIN read of /proc beside the processes, as the
// mounts of its sandbox (broker/box.sh appzygote). OUTDIR/DOMAIN/args has bwrap's arguments, one per line: over every file of /proc the
// domain may not read one that nobody may open (EACCES, for libc and for system calls alike), over a directory of only such files a copy
// of its names. What the domain may read stays the sandbox' own procfs, no other's is mounted. A name the policy does not know has the
// label of the nearest directory above it, which no app reads: what a newer kernel adds is refused as well.
// Not covered: /proc/PID (/proc/net is a link into it), which is there only once the process is; stat of a refused file gives its owner and mode 0.
#include <dirent.h>
#include <fcntl.h>
#include <limits.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <string>
#include <utility>
#include <vector>

#include <sepol/policydb/services.h>
#include <sepol/sepol.h>

namespace {

enum class View { kClosed, kMixed, kOpen };   // nothing of it is readable, some, all as the kernel has it

struct Rights { bool search, read; };

[[noreturn]] void die(const std::string& what) {
    std::cerr << "ahl_proc_view: " << what << ": " << strerror(errno) << std::endl;
    exit(1);
}

class Domain {
  public:
    Domain(const std::string& name, const std::string& dir) : tree_(dir + "/tree"), none_(dir + "/none") {
        const std::string context = "u:r:" + name + ":s0";
        if (sepol_context_to_sid(context.c_str(), context.size() + 1, &source_) != 0) die("no domain " + name);
        if (mkdir(dir.c_str(), 0700) != 0 || mkdir(tree_.c_str(), 0700) != 0) die(dir);
        const int32_t fd = open(none_.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0);
        if (fd < 0) die(none_);
        close(fd);
        args_.open(dir + "/args");
    }

    void write() {
        for (const auto& [name, mode] : entries("")) {
            // a process, or a link into one (self, mounts, net)
            if (isdigit(name[0]) || S_ISLNK(mode)) continue;
            entry("/" + name, mode);
        }
        for (const auto& [from, to] : masks_) args_ << "--ro-bind\n" << from << "\n/proc" << to << "\n";
        args_.flush();
        if (!args_) die("args");
    }

  private:
    static std::map<std::string, mode_t> entries(const std::string& path) {
        std::map<std::string, mode_t> r;
        DIR* d = opendir(("/proc" + path).c_str());
        if (d == nullptr) return r;   // root's alone: closed to an app by its mode already
        while (const dirent* e = readdir(d)) {
            struct stat s;
            if (strcmp(e->d_name, ".") != 0 && strcmp(e->d_name, "..") != 0 && fstatat(dirfd(d), e->d_name, &s, AT_SYMLINK_NOFOLLOW) == 0) r[e->d_name] = s.st_mode;
        }
        closedir(d);
        return r;
    }

    Rights rights(const std::string& path, const char* cls) {
        sepol_security_class_t c;
        sepol_security_id_t target;
        if (sepol_string_to_security_class(cls, &c) != 0 || sepol_genfs_sid("proc", path.c_str(), c, &target) != 0) die("no label for " + path);
        const auto may = [&](const char* perm) {
            sepol_access_vector_t av;
            sepol_av_decision avd;
            return sepol_string_to_av_perm(c, perm, &av) == 0 && sepol_compute_av(source_, target, c, av, &avd) == 0 && (avd.allowed & av) == av;
        };
        return {strcmp(cls, "dir") == 0 && may("search"), may("open") && may("read")};
    }

    // PATH's view; what is closed is masked, a directory that is closed as a whole by one mount
    View entry(const std::string& path, mode_t mode) {
        const size_t before = masks_.size();
        const View v = S_ISDIR(mode) ? directory(path) : rights(path, "file").read ? View::kOpen : View::kClosed;
        if (v != View::kClosed) return v;
        masks_.resize(before);
        masks_.emplace_back(S_ISDIR(mode) ? tree_ + path : none_, path);
        return v;
    }

    // also makes the directory's copy, which is mounted if nothing in it is open
    View directory(const std::string& path) {
        const Rights r = rights(path, "dir");
        const std::string copy = tree_ + path;
        if (mkdir(copy.c_str(), 0700) != 0) die(copy);
        bool closed = true, open = true;
        if (r.search) {
            for (const auto& [name, mode] : entries(path)) {
                const std::string in = path + "/" + name, to = tree_ + in;
                if (S_ISLNK(mode)) {
                    char target[PATH_MAX];
                    const ssize_t n = readlink(("/proc" + in).c_str(), target, sizeof(target) - 1);
                    if (n > 0 && (target[n] = '\0', symlink(target, to.c_str())) != 0) die(to);
                    continue;
                }
                const View v = entry(in, mode);
                if (!S_ISDIR(mode) && link(none_.c_str(), to.c_str()) != 0) die(to);
                closed = closed && v == View::kClosed;
                open = open && v == View::kOpen;
            }
        }
        if (chmod(copy.c_str(), (r.search ? 0111 : 0) | (r.read ? 0444 : 0)) != 0) die(copy);
        return closed ? View::kClosed : open ? View::kOpen : View::kMixed;
    }

    sepol_security_id_t source_;
    const std::string tree_, none_;
    std::ofstream args_;
    std::vector<std::pair<std::string, std::string>> masks_;   // what is mounted, and where below /proc
};

}  // namespace

int main(int argc, char** argv) {
    if (argc < 4) {
        std::cerr << "usage: ahl_proc_view POLICY OUTDIR DOMAIN..." << std::endl;
        return 2;
    }
    FILE* f = fopen(argv[1], "re");
    if (f == nullptr || sepol_set_policydb_from_file(f) != 0) die(argv[1]);
    fclose(f);
    umask(0);
    if (mkdir(argv[2], 0700) != 0) die(argv[2]);
    for (int32_t i = 3; i < argc; i++) Domain(argv[i], std::string(argv[2]) + "/" + argv[i]).write();
    return 0;
}

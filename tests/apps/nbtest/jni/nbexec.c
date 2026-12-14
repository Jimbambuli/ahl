// libnbexec.so: a program in nbtest's native library directory (named as a library, so that the package manager extracts
// it), built as x86_64 and as arm64 code; nbtest runs it with execve and with Runtime.exec. An arm64 program is run by the
// native bridge's program runner, as the kernel of a device runs it (binfmt_misc). Line 1 is the same for both, line 2 not.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char** argv) {
    const char* name = strrchr(argv[0], '/');
    const char* mark = getenv("NB_MARK");
#if defined(__x86_64__)
    const char* abi = "x86_64";
#else
    const char* abi = "arm64";
#endif
    printf("run %s args %d last %s env %s\n", name != NULL ? name + 1 : argv[0], argc, argv[argc - 1], mark != NULL ? mark : "none");
    printf("%s uid %u gid %u\n", abi, (uint32_t)getuid(), (uint32_t)getgid());
    return 7;
}

// The messages on the socket of the shared storage's program (storage.c), one datagram each: this head, then names, each with its NUL.
// The answer: int32_t errno (0: done), then a text.
#include <stdint.h>
#include <sys/ioctl.h>
#define STORAGE_BY_PROCESS 0xffffffffu
enum {
    STORAGE_SESSION = 1,   // with MediaProvider's session (a SEQPACKET socket); names: the user. Answered when it serves; the connection ends with the session, and the session with it
    STORAGE_MOUNT,         // with /dev/fuse's descriptor of a new mount; uid: the app's, or STORAGE_BY_PROCESS; names: the packages with directories of their own mounted within
    STORAGE_PROCESS,       // process pid has uid: its calls at the mounts of STORAGE_BY_PROCESS are that uid's; an isolated one's (also named by STORAGE_RECEIVER) are refused at every mount.
                           // names: its number in its own pid namespace, by which a number that is another process' meanwhile is refused (ESRCH)
    STORAGE_STATE,         // the text: what there is
    STORAGE_RECEIVER,      // as STORAGE_PROCESS, for one that has no path at those mounts: a file there which it was handed open it may open again, if MediaProvider lets its uid
    STORAGE_HOLD,          // the machine is about to sleep: every process of the apps' sandboxes stops until this connection ends, STORAGE_HOLD_MS at most.
                           // Answered when none is in a call any more, or after 2 s (EBUSY; they stay stopped); the text: how many
};
#define STORAGE_HOLD_MS 9000   // awake: before ActivityManager's 10 s for a broadcast
struct storage_message { uint32_t what, uid; int32_t pid; };
// ioctl of a file open at a mount: the lower file it is; zeros if what is read is not that file's content (MediaProvider changes it). aosp/vendor/ahl/rpc has these too
struct storage_file { uint64_t dev, ino; };
#define STORAGE_FILE _IOR('A', 0xf5, struct storage_file)

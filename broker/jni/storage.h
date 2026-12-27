// The messages on the socket of the shared storage's program (storage.c), one datagram each: this head, then names, each with its NUL.
// The answer: int32_t errno (0: done), then a text.
#include <stdint.h>
#define STORAGE_BY_PROCESS 0xffffffffu
enum {
    STORAGE_SESSION = 1,   // with MediaProvider's session (a SEQPACKET socket); names: the user. Answered when it serves; the connection ends with the session, and the session with it
    STORAGE_MOUNT,         // with /dev/fuse's descriptor of a new mount; uid: the app's, or STORAGE_BY_PROCESS; names: the packages with directories of their own mounted within
    STORAGE_PROCESS,       // process pid, not waited for yet, has uid (STORAGE_BY_PROCESS' mounts)
    STORAGE_STATE,         // the text: what there is
};
struct storage_message { uint32_t what, uid; int32_t pid; };

// libahl_extractload.so FILE [N]: N (12) threads at once each open FILE with an AMediaExtractor and read all samples of
// its tracks: mediaextractor serves the N extractors at the same time, so that its session with the system adds
// connections (and their threads) on demand. Prints the extractors that read samples; exit status 0 if all N did.
#include <fcntl.h>
#include <inttypes.h>
#include <media/NdkMediaExtractor.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

static const char* gPath;

static void* open_one(void* arg) {
    (void)arg;
    uintptr_t samples = 0;
    const int32_t fd = open(gPath, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) != 0) return NULL;
    AMediaExtractor* ex = AMediaExtractor_new();
    if (AMediaExtractor_setDataSourceFd(ex, fd, 0, st.st_size) == AMEDIA_OK) {
        const size_t tracks = AMediaExtractor_getTrackCount(ex);
        for (size_t t = 0; t < tracks; t++) AMediaExtractor_selectTrack(ex, t);
        const size_t cap = 1u << 20;
        uint8_t* b = malloc(cap);
        while (b != NULL && AMediaExtractor_readSampleData(ex, b, cap) >= 0) {
            samples++;
            AMediaExtractor_advance(ex);
        }
        free(b);
    }
    AMediaExtractor_delete(ex);
    close(fd);
    return (void*)samples;
}

int main(int argc, char** argv) {
    if (argc < 2) { printf("extractload: FILE [N]\n"); return 2; }
    gPath = argv[1];
    const uint32_t n = argc > 2 ? (uint32_t)strtoul(argv[2], NULL, 10) : 12u;
    const uint32_t count = n < 64u ? n : 64u;
    pthread_t threads[64];
    for (uint32_t i = 0; i < count; i++) pthread_create(&threads[i], NULL, open_one, NULL);
    uint32_t done = 0;
    uintptr_t least = UINTPTR_MAX;
    for (uint32_t i = 0; i < count; i++) {
        void* samples = NULL;
        pthread_join(threads[i], &samples);
        if ((uintptr_t)samples > 0u) done++;
        if ((uintptr_t)samples < least) least = (uintptr_t)samples;
    }
    printf("extractload: %u of %u extractors read samples (at least %" PRIuPTR " samples each)\n", done, count, least);
    return done == count ? 0 : 1;
}

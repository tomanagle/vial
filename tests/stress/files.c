// Writes files that anyone can check, and reads them back in all the ways that Linux has: from its cache,
// past it, after emptying it, and as memory.
//
//   files write FOLDER THREADS SECONDS [MB]    leaves the last files there, with what should be in them. It stops
//                                              early after writing that much
//   files check FOLDER                         looks at those. This works on a Mac too
#define _GNU_SOURCE
#include "pattern.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

enum { MB = 1 << 20, WORDS = MB / 8, FILES = 4, LARGEST = 96 };

static atomic_long wrong, failed, looked;
static const char *folder;

static void look(const uint64_t *data, uint64_t key, long at, const char *how, const char *path) {
    for (long n = 0; n < WORDS; n++)
        if (data[n] != mix(key + at * WORDS + n) && atomic_fetch_add(&wrong, 1) < 20)
            printf("WRONG %s: %s, %ld MB + %ld\n", path, how, at, n * 8);
    atomic_fetch_add(&looked, 1);
}

static void complain(const char *what, const char *path) {
    if (atomic_fetch_add(&failed, 1) < 20) printf("FAILED to %s %s: %s\n", what, path, strerror(errno));
}

static uint64_t *buffer(void) {
    void *at = NULL;
    if (posix_memalign(&at, 16384, MB)) abort();
    return at;
}

static void read_all(int fd, uint64_t *data, uint64_t key, long size, const char *how, const char *path) {
    for (long n = 0; n < size; n++)
        if (pread(fd, data, MB, n * MB) != MB) complain("read", path);
        else look(data, key, n, how, path);
}

static int check(void) {
    uint64_t *data = buffer();
    for (int t = 0; t < 64; t++)
        for (int n = 0; n < FILES; n++) {
            char path[1024];
            unsigned long key;
            long size;
            snprintf(path, sizeof path, "%s/%d-%d.key", folder, t, n);
            FILE *f = fopen(path, "r");
            if (!f) continue;
            if (fscanf(f, "%lu %ld", &key, &size) != 2) complain("understand", path);
            fclose(f);
            snprintf(path, sizeof path, "%s/%d-%d", folder, t, n);
            int fd = open(path, O_RDONLY);
            if (fd < 0) {
                complain("open", path);
                continue;
            }
            if (lseek(fd, 0, SEEK_END) != size * MB) complain("find all of", path);
            read_all(fd, data, key, size, "at the end", path);
            close(fd);
        }
    printf("%ld wrong words and %ld failures, in %ld MB of files that were left\n", (long)wrong, (long)failed, (long)looked);
    return wrong || failed || !looked;
}

#ifdef __linux__
static atomic_long wrote;
static time_t end;
static long enough = 1L << 40;

static void write_one(const char *path, uint64_t *data, uint64_t key, long size, int direct, int sync) {
    int fd = open(path, O_CREAT | O_TRUNC | O_RDWR | (direct ? O_DIRECT : 0), 0644);
    if (fd < 0) return complain("make", path);
    for (long n = 0; n < size; n++) {
        for (long w = 0; w < WORDS; w++) data[w] = mix(key + n * WORDS + w);
        if (pwrite(fd, data, MB, n * MB) != MB) complain("write", path);
    }
    if (sync && fsync(fd)) complain("sync", path);
    if (close(fd)) complain("close", path);
    atomic_fetch_add(&wrote, size);
}

static void read_one(const char *path, uint64_t *data, uint64_t key, long size, int how) {
    int fd = open(path, O_RDONLY | (how == 0 ? O_DIRECT : 0));
    if (fd < 0) return complain("open", path);
    if (how == 1) {
        void *all = mmap(NULL, size * MB, PROT_READ, MAP_SHARED, fd, 0);
        if (all == MAP_FAILED) complain("map", path);
        else {
            for (long n = 0; n < size; n++) look((uint64_t *)all + n * WORDS, key, n, "as memory", path);
            munmap(all, size * MB);
        }
    } else {
        if (how == 2) {
            fdatasync(fd);
            posix_fadvise(fd, 0, 0, POSIX_FADV_DONTNEED);
        }
        read_all(fd, data, key, size, how == 0 ? "past the cache" : how == 2 ? "after emptying the cache" : "from the cache", path);
    }
    close(fd);
}

static void *work(void *number) {
    uint64_t *data = buffer(), keys[FILES], s = mix(time(NULL) * 31 + (uintptr_t)number);
    long sizes[FILES] = {0};
    char paths[FILES][1024];
    for (int n = 0; n < FILES; n++) snprintf(paths[n], sizeof paths[n], "%s/%ld-%d", folder, (long)number, n);
    for (int n = 0; time(NULL) < end && wrote < enough; n = (n + 1) % FILES) {
        s = mix(s + 1);
        keys[n] = s;
        sizes[n] = 1 + (s >> 8) % LARGEST;
        write_one(paths[n], data, keys[n], sizes[n], s >> 30 & 1, s >> 31 & 1);
        int other = (s >> 33) % FILES;
        if (sizes[other]) read_one(paths[other], data, keys[other], sizes[other], (s >> 40) % 4);
    }
    for (int n = 0; n < FILES; n++) {
        if (!sizes[n]) continue;
        char path[1100];
        snprintf(path, sizeof path, "%s.key", paths[n]);
        FILE *f = fopen(path, "w");
        if (!f || fprintf(f, "%lu %ld\n", keys[n], sizes[n]) < 0 || fclose(f)) complain("write", path);
    }
    return NULL;
}

static int write_and_read(int threads) {
    pthread_t all[threads];
    for (long n = 0; n < threads; n++) pthread_create(&all[n], NULL, work, (void *)n);
    for (int n = 0; n < threads; n++) pthread_join(all[n], NULL);
    printf("%ld wrong words and %ld failures, in %.1f GB written and %.1f GB read\n", (long)wrong, (long)failed, wrote / 1024.0,
           looked / 1024.0);
    return wrong || failed;
}
#endif

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    folder = argv[2];
    if (!strcmp(argv[1], "check")) return check();
#ifdef __linux__
    if (argc == 5 || argc == 6) {
        if (argc == 6) enough = atol(argv[5]);
        end = time(NULL) + atoi(argv[4]);
        return write_and_read(atoi(argv[3]));
    }
#endif
    return 2;
}

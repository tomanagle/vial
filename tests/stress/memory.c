// Checks memory while the use of it goes up and down. New memory has to be all zeros, and what was written
// has to be there still, both now and then and before it's given back.
//
//   memory THREADS MAX_MB SECONDS [SEED]
#define _GNU_SOURCE
#include "pattern.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

enum { MB = 1 << 20, SLOTS = 64, WAVE = 6 };

struct region {
    uint64_t *at, key;
    size_t words;
};

static atomic_long used, wrong, refused, count, fresh, checked;
static long max;
static time_t end;
static uint64_t seed;

static void complain(const char *when, struct region *r, size_t n, uint64_t expected) {
    if (atomic_fetch_add(&wrong, 1) < 20)
        printf("WRONG %s: %p + %zu has %016lx instead of %016lx\n", when, (void *)r->at, n * 8, r->at[n], expected);
}

static void check(struct region *r) {
    for (size_t n = 0; n < r->words; n++)
        if (r->at[n] != mix(r->key + n)) complain("old memory", r, n, mix(r->key + n));
    atomic_fetch_add(&checked, r->words * 8 / MB);
}

static void take(struct region *r, uint64_t s) {
    // Most are small, and some are big.
    long mb = 1 + (s >> 44) % ((s >> 40) % 8 == 0 ? 200 : 24);
    if (atomic_fetch_add(&used, mb) + mb > max) {
        atomic_fetch_sub(&used, mb);
        usleep(2000);
        return;
    }
    r->at = mmap(NULL, mb * MB, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (r->at == MAP_FAILED) {
        atomic_fetch_add(&refused, 1);
        atomic_fetch_sub(&used, mb);
        r->at = NULL;
        return;
    }
    if (s >> 52 & 1) madvise(r->at, mb * MB, MADV_HUGEPAGE);
    r->words = mb * MB / 8;
    r->key = mix(s ^ (uintptr_t)r->at);
    for (size_t n = 0; n < r->words; n++) {
        if (r->at[n]) complain("new memory", r, n, 0);
        r->at[n] = mix(r->key + n);
    }
    atomic_fetch_add(&count, 1);
    atomic_fetch_add(&fresh, mb);
}

static void give(struct region *r) {
    check(r);
    munmap(r->at, r->words * 8);
    atomic_fetch_sub(&used, r->words * 8 / MB);
    r->at = NULL;
}

static void *work(void *number) {
    struct region slots[SLOTS] = {0};
    uint64_t s = mix(seed + (uintptr_t)number * 977 + 1);
    while (time(NULL) < end) {
        // Everyone follows the same waves: most of the memory is in use for a while, and then nearly none.
        const int full[] = {85, 85, 20, 3};
        int wave = time(NULL) / WAVE % 4;
        s = mix(s + 1);
        struct region *r = &slots[s % SLOTS];
        int want = (int)((s >> 24) % 100) < full[wave];
        if (!r->at) {
            if (want) take(r, s);
        } else if (!want) {
            give(r);
        } else if (s >> 20 & 1) {
            check(r);
        }
        if (wave == 3) usleep(20000);
    }
    for (int n = 0; n < SLOTS; n++)
        if (slots[n].at) give(&slots[n]);
    return NULL;
}

int main(int argc, char **argv) {
    if (argc < 4) return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    int threads = atoi(argv[1]);
    max = atol(argv[2]);
    end = time(NULL) + atoi(argv[3]);
    seed = argc > 4 ? strtoull(argv[4], NULL, 10) : (uint64_t)time(NULL);
    pthread_t all[threads];
    for (long n = 0; n < threads; n++) pthread_create(&all[n], NULL, work, (void *)n);
    for (int n = 0; n < threads; n++) pthread_join(all[n], NULL);
    printf("%ld wrong words and %ld refusals, in %ld GB of new memory, read %ld times on average (seed %lu)\n", (long)wrong,
           (long)refused, fresh / 1024, checked / (fresh + 1), seed);
    return wrong || refused;
}

// Maps and unmaps memory at random and compares what's there with what should be: at low addresses, on both
// sides of 4 GB, and at high ones. Programs for Intel CPUs find other rules at each of them. Prints what went
// wrong, or "ok".
#define _GNU_SOURCE
#include <errno.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

enum { PAGE = 4096, PAGES = 64 };
static unsigned seed = 1;
static int below(int limit) { return rand_r(&seed) % limit; }

static void expect(const char *what, long got, long wanted) {
    if (got == wanted) return;
    printf("%s: %ld instead of %ld (%s)\n", what, got, wanted, strerror(errno));
    exit(1);
}

static int is_there(char *page) {
    unsigned char unused;
    return mincore(page, PAGE, &unused) == 0;
}

// Each page that's there begins with a number, which it has to keep.
static int number[PAGES];

static void check(const char *where, int step, char *window) {
    for (int i = 0; i < PAGES; i++) {
        int there = is_there(window + i * PAGE), got = there ? *(int *)(window + i * PAGE) : 0;
        if (there == (number[i] != 0) && got == number[i]) continue;
        printf("%s, step %d, page %d: %d instead of %d\n", where, step, i, got, number[i]);
        exit(1);
    }
}

static void try_window(const char *where, uintptr_t at) {
    int next = 1;
    char *window = mmap((void *)at, PAGES * PAGE, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | (at ? MAP_FIXED : 0), -1, 0);
    if (window == MAP_FAILED) expect(where, 0, 1);
    expect(where, munmap(window, PAGES * PAGE), 0);
    memset(number, 0, sizeof number);
    for (int step = 0; step < 3000; step++) {
        int first = below(PAGES), count = 1 + below(below(2) ? PAGES - first : (PAGES - first + 3) / 4);
        char *start = window + first * PAGE;
        // The last page counts even if only a byte of it is meant.
        size_t length = count * PAGE - (below(2) ? 0 : below(PAGE));
        switch (below(3)) {
        case 0:
            if (mmap(start, length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0) != start) expect("mmap", 0, 1);
            for (int i = first; i < first + count; i++) *(int *)(window + i * PAGE) = number[i] = next++;
            break;
        case 1:
            // Nothing or only some of it may be there.
            expect("munmap", munmap(start, length), 0);
            for (int i = first; i < first + count; i++) number[i] = 0;
            break;
        case 2: {
            // Make one mapping shorter.
            int keep = 1 + below(count);
            if (mmap(start, count * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0) != start) expect("mmap", 0, 1);
            for (int i = first; i < first + count; i++) *(int *)(window + i * PAGE) = number[i] = next++;
            if (mremap(start, count * PAGE, keep * PAGE, 0) != start) expect("mremap", 0, 1);
            for (int i = first + keep; i < first + count; i++) number[i] = 0;
        }
        }
        check(where, step, window);
    }
    expect("munmap of nothing", munmap(window, 0) == -1 && errno == EINVAL, 1);
    expect("munmap in a page", munmap(window + 1, PAGE) == -1 && errno == EINVAL, 1);
    expect("munmap of all", munmap(window, PAGES * PAGE), 0);
}

static volatile int helped;
static int help(void *unused) {
    helped = 1;
    return 0;
}

int main(void) {
    alarm(60);
    uintptr_t middle = 1ul << 32;
    try_window("low", 0x50000000);
    try_window("up to 4 GB", middle - PAGES * PAGE);
    try_window("across 4 GB", middle - PAGES / 2 * PAGE);
    try_window("from 4 GB", middle);
    try_window("high", 0);

    // What's free again gets used again. 1 MB each time would fill any part of the addresses otherwise.
    for (int i = 0; i < 20000; i++) {
        int low = 0;
#ifdef MAP_32BIT
        low = i % 2 ? MAP_32BIT : 0;
#endif
        char *p = mmap(0, (1 << 20) - 5, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | low, -1, 0);
        if (p == MAP_FAILED) expect("mmap again and again", i, 20000);
        if (low) expect("a low address", (uintptr_t)p >> 31, 0);
        expect("munmap again and again", munmap(p, (1 << 20) - 5), 0);
    }

    // LeakSanitizer looks for lost memory from a helper that shares it. FEX can't do that, but it has to say so.
    char *stack = mmap(0, 1 << 20, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    int helper = clone(help, stack + (1 << 20), CLONE_VM | CLONE_FS | CLONE_FILES | CLONE_UNTRACED, 0);
    if (helper == -1) {
        expect("a helper that shares memory", errno, ENOSYS);
    } else {
        expect("waiting for the helper", waitpid(helper, 0, __WALL), helper);
        expect("what the helper did", helped, 1);
    }
    puts("ok");
}

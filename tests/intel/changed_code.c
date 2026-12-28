// Makes code, runs it, changes it, and checks that the change counts. It does so in all the ways in which
// languages that compile while they run do it. Prints what went wrong, or "ok".
#define _GNU_SOURCE
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/shm.h>
#include <unistd.h>

enum { PAGE = 4096, SIZE = 64 * PAGE };
static unsigned char *run_at;
static volatile int stop;

// Writes a function that returns a number.
static void write_code(unsigned char *at, int number) {
    unsigned char code[] = {0xb8, number, number >> 8, number >> 16, 0, 0xc3};
    memcpy(at, code, sizeof code);
}

static void check(const char *how, unsigned char *code, int number) {
    int got = ((int (*)(void))code)();
    if (got == number) return;
    printf("%s: %d instead of %d\n", how, got, number);
    _exit(1);
}

static void *run_neighbour(void *unused) {
    while (!stop) ((int (*)(void))(run_at + 64))();
    return 0;
}

int main(void) {
    int file = memfd_create("code", 0);
    ftruncate(file, SIZE);
    run_at = mmap(0, SIZE, PROT_READ | PROT_EXEC, MAP_SHARED, file, 0);

    // .NET maps the memory once more for every change.
    for (int n = 1; n < 1000; n++) {
        unsigned char *w = mmap(0, SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0);
        write_code(w, n);
        check("a new mapping", run_at, n);
        write_code(w, n + 1000);
        check("the same mapping", run_at, n + 1000);
        munmap(w, SIZE);
    }
    unsigned char *w = mmap(0, 4 * PAGE, PROT_READ, MAP_SHARED, file, 4 * PAGE);
    for (int n = 1; n < 500; n++) {
        mprotect(w + PAGE, 2 * PAGE, PROT_READ | PROT_WRITE);
        write_code(w + 2 * PAGE, n);
        mprotect(w + PAGE, 2 * PAGE, PROT_READ);
        check("a mapping that can be written to again", run_at + 6 * PAGE, n);
    }
    int memory = shmget(IPC_PRIVATE, SIZE, IPC_CREAT | 0700);
    unsigned char *shared = shmat(memory, 0, SHM_RDONLY | SHM_EXEC);
    for (int n = 1; n < 500; n++) {
        w = shmat(memory, 0, 0);
        write_code(w, n);
        check("shared memory", shared, n);
        shmdt(w);
    }
    shmctl(memory, IPC_RMID, 0);
    unsigned char *both = mmap(0, SIZE, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    for (int n = 1; n < 1000; n++) {
        write_code(both, n);
        check("memory that can be written to and run", both, n);
    }

    // Meanwhile, other threads keep running code in the same page.
    unsigned char *a = mmap(0, PAGE, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0);
    unsigned char *b = mmap(0, PAGE, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0);
    write_code(a + 64, 1);
    pthread_t threads[4];
    for (int i = 0; i < 4; i++) pthread_create(&threads[i], 0, run_neighbour, 0);
    for (int n = 1; n < 10000; n++) {
        write_code(n % 2 ? a : b, n);
        check("two mappings and other threads", run_at, n);
    }
    stop = 1;
    for (int i = 0; i < 4; i++) pthread_join(threads[i], 0);
    puts("ok");
}

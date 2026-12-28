// Replaces code that other threads run, or have called something from, as Java and .NET do it. A CPU has to
// run the new code after a jump, and in other threads after an instruction like CPUID.
// Takes the seconds for the last check. Prints what went wrong, or "ok".
#define _GNU_SOURCE
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

enum { PAGE = 4096, TIMES = 100, PAGES = 16, SLOTS = 16, THREADS = 24 };
typedef int function(void);

static void wrong(const char *how, int got, int expected) {
    printf("%s: %d instead of %d\n", how, got, expected);
    fflush(stdout);
    _exit(1);
}

static void cpuid(void) {
    unsigned a = 0, b, c = 0, d;
    __asm__ volatile("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d));
}

static unsigned char *new_pages(int count) {
    return mmap(0, count * PAGE, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
}

static unsigned char *put(unsigned char *at, const char *code, int size) { return memcpy(at, code, size) + size; }
static unsigned char *put4(unsigned char *at, int n) { return memcpy(at, &n, 4) + 4; }
static unsigned char *put8(unsigned char *at, void *p) { return memcpy(at, &p, 8) + 8; }

// Writes a function that calls another one directly, and returns what that returned.
static void write_caller(unsigned char *at, unsigned char *target) {
    at = put(at, "\x48\x83\xec\x08\xe8", 5); // sub rsp, 8; call
    at = put4(at, target - (at + 4));
    put(at, "\x48\x83\xc4\x08\xc3", 5); // add rsp, 8; ret
}

// Writes a function that waits for `flag` if there is one, calls `callee`, and then returns a number.
// Returns where the number is.
static unsigned char *write_waiting(unsigned char *at, volatile int *flag, void *callee, int number) {
    at = put(at, "\x48\x83\xec\x08", 4); // sub rsp, 8
    if (flag) {
        at = put8(put(at, "\x48\xb8", 2), (void *)flag); // mov rax, flag
        at = put(at, "\xc7\x40\x04\x01\x00\x00\x00", 7); // mov dword [rax + 4], 1
        at = put(at, "\xf3\x90\x83\x38\x00\x74\xf9", 7); // l: pause; cmp dword [rax], 0; je l
    }
    at = put8(put(at, "\x48\xb8", 2), callee); // mov rax, callee
    at = put(at, "\xff\xd0\xb8", 3);           // call rax; mov eax, number
    unsigned char *result = at;
    put(put4(at, number), "\x48\x83\xc4\x08\xc3", 5); // add rsp, 8; ret
    return result;
}

static void *run_once(void *code) { return (void *)(long)((function *)code)(); }

// A function that is called changes the code that called it.
static unsigned char *to_change;
static int change_caller(void) {
    if (to_change) put4(to_change, 2);
    return 0;
}
static void changed_by_callee(void) {
    for (int i = 0; i < TIMES; i++) {
        unsigned char *code = new_pages(2);
        unsigned char *number = write_waiting(code + PAGE, 0, change_caller, 1);
        write_caller(code, code + PAGE);
        // Another thread runs both first, so that this one can use what was translated for it.
        pthread_t thread;
        to_change = 0;
        pthread_create(&thread, 0, run_once, code);
        pthread_join(thread, 0);
        to_change = number;
        int got = ((function *)code)();
        if (got != 2) wrong("a function changed what called it", got, 2);
        munmap(code, 2 * PAGE);
    }
}

// Another thread changes the end of a function while it waits in the middle.
static int serialize(void) {
    cpuid();
    return 0;
}
static void changed_while_waiting(void) {
    for (int i = 0; i < TIMES; i++) {
        volatile int flags[2] = {0, 0};
        unsigned char *code = new_pages(1);
        unsigned char *number = write_waiting(code, flags, serialize, 1);
        pthread_t thread;
        pthread_create(&thread, 0, run_once, code);
        while (!flags[1]) usleep(10);
        put4(number, 2);
        __atomic_store_n(&flags[0], 1, __ATOMIC_SEQ_CST);
        void *got;
        pthread_join(thread, &got);
        if ((long)got != 2) wrong("a function was changed while it waited", (long)got, 2);
        munmap(code, PAGE);
    }
}

// A function changes itself, and has much to remember meanwhile. Each time must leave nothing behind.
extern char changes_itself[], changes_itself_end[];
#define ALL(X) X(0) X(1) X(2) X(3) X(4) X(5) X(6) X(7) X(8) X(9) X(10) X(11) X(12) X(13) X(14) X(15)
#define LOAD(n) "vmovdqu 32*" #n "(%rsi), %ymm" #n "\n"
#define STORE(n) "vmovdqu %ymm" #n ", 32*" #n "(%rdx)\n"
__asm__(".text\nchanges_itself:\n" ALL(LOAD) ALL(STORE) "movb %dil, 1f+1(%rip)\n" ALL(LOAD) ALL(STORE)
        "1: mov $0, %eax\nvzeroupper\nret\nchanges_itself_end:\n");

static void *change_itself(void *unused) {
    static char from[512] = "something to copy", to[512];
    unsigned char *code = new_pages(1);
    memcpy(code, changes_itself, changes_itself_end - changes_itself);
    for (int i = 0; i < 80000; i++) {
        int got = ((int (*)(int, void *, void *))code)(i & 127, from, to);
        if (got != (i & 127) || memcmp(from, to, sizeof to)) wrong("a function changed itself", got, i & 127);
    }
    return 0;
}

// Many threads run small functions, while two others replace those that nobody runs at the moment.
static struct { int readers, writing, value; } slots[PAGES * SLOTS];
static unsigned char *functions, *callers;
static volatile int stop;
static long runs, changes;

static unsigned next(unsigned *state) {
    *state = *state * 1664525 + 1013904223;
    return *state >> 8;
}

static unsigned char *function_at(int slot) { return functions + slot / SLOTS * PAGE + slot % SLOTS * 64; }

static void *run_functions(void *number) {
    unsigned state = (long)number;
    long count = 0;
    while (!stop) {
        int slot = next(&state) % (PAGES * SLOTS);
        if (__atomic_load_n(&slots[slot].writing, __ATOMIC_SEQ_CST)) continue;
        __atomic_add_fetch(&slots[slot].readers, 1, __ATOMIC_SEQ_CST);
        if (!__atomic_load_n(&slots[slot].writing, __ATOMIC_SEQ_CST)) {
            cpuid();
            int direct = next(&state) % 2;
            int got = ((function *)(direct ? callers + slot * 32 : function_at(slot)))();
            if (got != slots[slot].value) wrong(direct ? "a replaced function, called directly" : "a replaced function", got, slots[slot].value);
            count++;
        }
        __atomic_sub_fetch(&slots[slot].readers, 1, __ATOMIC_SEQ_CST);
    }
    __atomic_add_fetch(&runs, count, __ATOMIC_SEQ_CST);
    return 0;
}

static void *replace_functions(void *number) {
    unsigned state = 1000 + (long)number;
    long count = 0;
    while (!stop) {
        int slot = next(&state) % (PAGES * SLOTS / 2) * 2 + (long)number;
        __atomic_store_n(&slots[slot].writing, 1, __ATOMIC_SEQ_CST);
        while (__atomic_load_n(&slots[slot].readers, __ATOMIC_SEQ_CST)) sched_yield();
        put4(function_at(slot) + 1, ++slots[slot].value);
        __atomic_store_n(&slots[slot].writing, 0, __ATOMIC_SEQ_CST);
        count++;
        if (next(&state) % 4 == 0) usleep(next(&state) % 50);
    }
    __atomic_add_fetch(&changes, count, __ATOMIC_SEQ_CST);
    return 0;
}

static void replaced_functions(double seconds) {
    functions = new_pages(PAGES);
    callers = new_pages(PAGES * SLOTS * 32 / PAGE);
    for (int i = 0; i < PAGES * SLOTS; i++) {
        put(function_at(i), "\xb8\x00\x00\x00\x00\xc3", 6); // mov eax, 0; ret
        write_caller(callers + i * 32, function_at(i));
    }
    pthread_t threads[THREADS], writers[2];
    for (long i = 0; i < THREADS; i++) pthread_create(&threads[i], 0, run_functions, (void *)i);
    for (long i = 0; i < 2; i++) pthread_create(&writers[i], 0, replace_functions, (void *)i);
    usleep(seconds * 1e6);
    stop = 1;
    for (int i = 0; i < THREADS; i++) pthread_join(threads[i], 0);
    for (int i = 0; i < 2; i++) pthread_join(writers[i], 0);
    if (getenv("VERBOSE")) printf("%ld runs, %ld changes\n", runs, changes);
}

int main(int count, char **arguments) {
    const char *only = getenv("ONLY");
    if (!only || *only == '1') changed_by_callee();
    if (!only || *only == '2') changed_while_waiting();
    if (!only || *only == '4') {
        pthread_t thread;
        pthread_create(&thread, 0, change_itself, 0);
        pthread_join(thread, 0);
    }
    if (!only || *only == '3') replaced_functions(count > 1 ? atof(arguments[1]) : 1);
    puts("ok");
}

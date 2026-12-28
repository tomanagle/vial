// Sends itself a lot of signals. The handlers do what the schedulers of Go and .NET do: they change
// registers and where the program continues, and they run code that has never run before. Then it checks
// that everything else still computes the right thing. Prints what went wrong, or "ok".
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>

static volatile long handled, called;
static volatile int stop, new_code;
static __thread volatile int in_detour;

static void fail(const char *what) {
    printf("%s\n", what);
    _exit(1);
}

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

// Makes a function that adds two numbers, and calls it. So there's something to translate every time.
enum { CODE_SIZE = 64 << 20 };
static uint8_t *code;
static size_t code_used;
static void run_new_code(void) {
    size_t at = __atomic_fetch_add(&code_used, 64, __ATOMIC_RELAXED);
    if (at + 64 > CODE_SIZE) return;
    uint8_t *p = code + at;
    uint32_t a = (uint32_t)at * 2654435761u, b = a ^ 0x5a5a5a5a;
    p[0] = 0xb8, memcpy(p + 1, &a, 4);  // mov $a, %eax
    p[5] = 0x05, memcpy(p + 6, &b, 4);  // add $b, %eax
    p[10] = 0xc3;                       // ret
    if (((uint32_t(*)(void))p)() != a + b) fail("new code computed something wrong");
}

__attribute__((used)) void in_the_detour(void) {
    __atomic_add_fetch(&called, 1, __ATOMIC_RELAXED);
    if (new_code) run_new_code();
    in_detour = 0;
}

// Saves everything, calls something, and carries on where the program was.
void detour(void);
asm("detour:\n"
    " pushfq; push %rax; push %rcx; push %rdx; push %rbx; push %rbp; push %rsi; push %rdi\n"
    " push %r8; push %r9; push %r10; push %r11; push %r12; push %r13; push %r14; push %r15\n"
    " mov %rsp, %rbx; sub $560, %rsp; and $-16, %rsp; fxsave (%rsp); cld\n"
    " call in_the_detour\n"
    " fxrstor (%rsp); mov %rbx, %rsp\n"
    " pop %r15; pop %r14; pop %r13; pop %r12; pop %r11; pop %r10; pop %r9; pop %r8\n"
    " pop %rdi; pop %rsi; pop %rbp; pop %rbx; pop %rdx; pop %rcx; pop %rax; popfq\n"
    " ret $128\n");

// Takes a detour if the signal came while the program was in `compute`.
extern char compute_begin[], compute_end[];
static void on_usr1(int signal, siginfo_t *info, void *context) {
    greg_t *r = ((ucontext_t *)context)->uc_mcontext.gregs;
    int before = errno;
    __atomic_add_fetch(&handled, 1, __ATOMIC_RELAXED);
    if (new_code) run_new_code();
    if ((char *)r[REG_RIP] >= compute_begin && (char *)r[REG_RIP] < compute_end && !in_detour) {
        in_detour = 1;
        r[REG_RSP] -= 128 + 8;
        *(uint64_t *)r[REG_RSP] = r[REG_RIP];
        r[REG_RIP] = (greg_t)detour;
    }
    errno = before;
}

// Uses every register and the flags, in loops with both kinds of jumps back.
__attribute__((noinline, noclone)) static uint64_t compute(uint64_t rounds) {
    uint64_t out;
    asm volatile(
        "push %%rbp; push %%rbx; sub $128, %%rsp; mov %1, %%rcx\n"
        "mov $1, %%rax; mov $2, %%rbx; mov $3, %%rdx; mov $4, %%rsi; mov $5, %%rdi; mov $6, %%rbp; mov $7, %%r8\n"
        "mov $8, %%r9; mov $9, %%r10; mov $10, %%r11; mov $11, %%r12; mov $12, %%r13; mov $13, %%r14; mov $14, %%r15\n"
        "movq %%rax, %%xmm0; movq %%rbx, %%xmm1\n"
        "compute_begin:\n"
        "1: add %%rbx, %%rax; adc %%rdx, %%rbx; sbb %%rsi, %%rdx; rol $7, %%rsi; xor %%rdi, %%rsi; add %%rbp, %%rdi\n"
        " adc $0, %%rbp; imul $31, %%r8, %%r8; add %%r9, %%r8; xor %%r10, %%r9; sub %%r11, %%r10; adc %%r12, %%r11\n"
        " ror $3, %%r12; add %%r13, %%r12; xor %%r14, %%r13; lea 5(%%r14,%%r15,2), %%r14; add %%rax, %%r15\n"
        " paddq %%xmm1, %%xmm0; pshufd $0x4e, %%xmm0, %%xmm1; push %%rax; push %%r15; pop %%rax; pop %%r15\n"
        " dec %%rcx; jnz 1b\n"
        " mov $50, %%ecx\n"
        "3: add %%rax, %%rbx; sub $1, %%ecx; jz 4f; xor %%rbx, %%r15; jmp 3b\n"
        "4: nop\n"
        "compute_end:\n"
        "movq %%xmm0, %%rcx; add %%rcx, %%rax; add %%rbx, %%rax; add %%rdx, %%rax; add %%rsi, %%rax; add %%rdi, %%rax\n"
        "add %%rbp, %%rax; add %%r8, %%rax; add %%r9, %%rax; add %%r10, %%rax; add %%r11, %%rax; add %%r12, %%rax\n"
        "add %%r13, %%rax; add %%r14, %%rax; add %%r15, %%rax; add $128, %%rsp; pop %%rbx; pop %%rbp\n"
        : "=a"(out) : "r"(rounds)
        : "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15", "xmm0", "xmm1", "memory", "cc");
    return out;
}

// Waits for a number that never changes, until a signal handler has it look at another number.
static uint64_t numbers[2] = {0, 1};
extern char wait_begin[], wait_end[];
__attribute__((noinline, noclone)) static void wait_for_number(void) {
    asm volatile("mov %0, %%rbx\nwait_begin: cmpq $0, (%%rbx)\nje wait_begin\nwait_end: nop\n" ::"r"(&numbers[0]) : "rbx", "cc", "memory");
}
static void on_usr2(int signal, siginfo_t *info, void *context) {
    greg_t *r = ((ucontext_t *)context)->uc_mcontext.gregs;
    if ((char *)r[REG_RIP] >= wait_begin && (char *)r[REG_RIP] < wait_end) r[REG_RBX] = (greg_t)&numbers[1];
}

// Signals the main thread, again and again, with 30 to 90 microseconds in between.
static void *send(void *signal) {
    pid_t us = getpid();
    unsigned random = 1;
    while (!stop) {
        syscall(SYS_tgkill, us, us, (int)(long)signal);
        random = random * 1103515245 + 12345;
        for (double until = now() + 30e-6 + 60e-6 * (random >> 16 & 255) / 256; now() < until;) {}
    }
    return 0;
}

int main(int argc, char **argv) {
    double each = atof(argv[1]), end;
    uint64_t right = compute(5000);
    code = mmap(0, CODE_SIZE, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    stack_t stack = {.ss_sp = malloc(1 << 18), .ss_size = 1 << 18};
    sigaltstack(&stack, 0);
    struct sigaction usr1 = {.sa_sigaction = on_usr1, .sa_flags = SA_SIGINFO | SA_ONSTACK | SA_RESTART};
    struct sigaction usr2 = {.sa_sigaction = on_usr2, .sa_flags = SA_SIGINFO | SA_ONSTACK | SA_RESTART};
    sigaction(SIGUSR1, &usr1, 0);
    sigaction(SIGUSR2, &usr2, 0);
    pthread_t sender;
    pthread_create(&sender, 0, send, (void *)SIGUSR1);

    for (new_code = 0; new_code < 2; new_code++) {
        for (end = now() + each; now() < end;) if (compute(5000) != right) fail("a signal changed a result");
    }
    if (handled < 100 || called < 100) fail("there were hardly any signals");

    new_code = 1;
    for (end = now() + each; now() < end;) {
        char start[5];
        int f = open("/proc/self/status", O_RDONLY);
        if (f < 0 || read(f, start, 5) != 5 || memcmp(start, "Name:", 5)) fail("a signal broke a system call");
        close(f);
    }
    for (end = now() + each; now() < end;) {
        pid_t child = fork(), ended;
        if (!child) {
            stop = 1;
            for (int n = 0; n < 20; n++) run_new_code();
            _exit(compute(5000) == right ? 7 : 8);
        }
        int status;
        while ((ended = waitpid(child, &status, 0)) < 0 && errno == EINTR) {}
        if (ended != child || !WIFEXITED(status) || WEXITSTATUS(status) != 7) fail("a signal broke a new process");
    }

    // Now one at a time, around the moment when we start to wait for it. It must end the waiting.
    stop = 1;
    pthread_join(sender, 0);
    usr1.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigaction(SIGUSR1, &usr1, 0);
    int n = 0, late = 0;
    for (end = now() + each; now() < end; n++) {
        struct itimerspec when = {.it_value.tv_nsec = 20000 + n % 400 * 100};
        struct sigevent what = {.sigev_notify = SIGEV_SIGNAL, .sigev_signo = SIGUSR1};
        struct timespec nap = {.tv_nsec = 20000000};
        timer_t timer;
        long before = handled;
        timer_create(CLOCK_MONOTONIC, &what, &timer);
        timer_settime(timer, 0, &when, 0);
        for (volatile int i = 0; i < n % 40 * 20; i++) {}
        if (handled == before && nanosleep(&nap, 0) == 0) late++;
        if (handled == before) fail("a signal got lost");
        timer_delete(timer);
    }
    // It can come after the comparison and before the nap, but that's rare.
    if (late > 2 + n / 50) fail("signals didn't end a system call");

    stop = 0;
    pthread_create(&sender, 0, send, (void *)SIGUSR2);
    for (n = 0; n < 200; n++) wait_for_number();
    stop = 1;
    pthread_join(sender, 0);
    puts("ok");
}

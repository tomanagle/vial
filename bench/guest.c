// Small measurements that run inside the VM, and an echo server for the Mac to measure against.
#define _GNU_SOURCE
#include <fcntl.h>
#include <linux/vm_sockets.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void die(const char *what) { perror(what); exit(1); }

static void *serve(void *arg) {
    int fd = (int)(intptr_t)arg;
    size_t size = 262144;
    char *buffer = malloc(size);
    ssize_t n;
    while ((n = read(fd, buffer, size)) > 0) {
        for (ssize_t done = 0, w; done < n; done += w)
            if ((w = send(fd, buffer + done, n - done, MSG_NOSIGNAL)) <= 0) goto out;
    }
out:
    free(buffer);
    close(fd);
    return NULL;
}

// Echoes on TCP or vsock until something connects and sends "Q" as its first byte.
static void echo(int vsock, int port) {
    int fd = socket(vsock ? AF_VSOCK : AF_INET, SOCK_STREAM, 0), one = 1;
    struct sockaddr_vm v = {.svm_family = AF_VSOCK, .svm_port = port, .svm_cid = VMADDR_CID_ANY};
    struct sockaddr_in i = {.sin_family = AF_INET, .sin_port = htons(port)};
    if (!vsock) setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (bind(fd, vsock ? (void *)&v : (void *)&i, vsock ? sizeof v : sizeof i) || listen(fd, 64)) die("listen");
    printf("ready 1\n");
    fflush(stdout);
    for (;;) {
        int c = accept(fd, NULL, NULL);
        char first = 0;
        if (c < 0) die("accept");
        if (!vsock) setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
        if (recv(c, &first, 1, MSG_PEEK) == 1 && first == 'Q') return;
        pthread_t t;
        pthread_create(&t, NULL, serve, (void *)(intptr_t)c);
        pthread_detach(t);
    }
}

static void memory(void) {
    size_t size = 1ul << 29;
    char *a = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    char *b = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (a == MAP_FAILED || b == MAP_FAILED) die("mmap");
    memset(a, 1, size);
    memset(b, 2, size);
    double t = now();
    for (int i = 0; i < 6; i++) { memcpy(b, a, size); __asm__ volatile("" ::: "memory"); }
    printf("mem_copy_gbs %.1f\n", 6 * (size / 1e9) / (now() - t));

    // Follows a random cycle through all of `a`, one cache line at a time.
    size_t n = size / 128;
    uint64_t *cell = (uint64_t *)a, seed = 88172645463325252ull;
    for (size_t i = 0; i < n; i++) cell[i * 16] = i;
    for (size_t i = n - 1; i > 0; i--) {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17;
        size_t j = seed % i;
        uint64_t s = cell[i * 16]; cell[i * 16] = cell[j * 16]; cell[j * 16] = s;
    }
    uint64_t at = 0;
    size_t steps = 8000000;
    t = now();
    for (size_t i = 0; i < steps; i++) at = cell[at * 16];
    double took = now() - t;
    __asm__ volatile("" :: "r"(at));
    printf("mem_latency_ns %.1f\n", took / steps * 1e9);
}

static void spawn(int count) {
    char *args[] = {"/bin/true", NULL}, *env[] = {NULL};
    double t = now();
    for (int i = 0; i < count; i++) {
        pid_t p;
        if (posix_spawn(&p, args[0], NULL, NULL, args, env)) die("spawn");
        waitpid(p, NULL, 0);
    }
    printf("spawn_us %.1f\n", (now() - t) / count * 1e6);
}

// Writes many small files, saves them to disk, reads them back and deletes them.
static void files(const char *dir, int count) {
    char path[256], data[4096];
    memset(data, 7, sizeof data);
    if (chdir(dir)) die(dir);
    double t = now();
    for (int i = 0; i < count; i++) {
        if (i % 100 == 0) { snprintf(path, sizeof path, "d%d", i / 100); mkdir(path, 0755); }
        snprintf(path, sizeof path, "d%d/f%d", i / 100, i);
        int fd = open(path, O_CREAT | O_WRONLY, 0644);
        if (fd < 0 || write(fd, data, sizeof data) != sizeof data) die(path);
        close(fd);
    }
    double written = now();
    int root = open(".", O_RDONLY);
    syncfs(root);
    printf("small_files_ms %.0f\nsmall_files_sync_ms %.0f\n", (now() - t) * 1e3, (now() - written) * 1e3);
    for (int i = 0; i < count; i++) {
        snprintf(path, sizeof path, "d%d/f%d", i / 100, i);
        unlink(path);
        if (i % 100 == 99) { snprintf(path, sizeof path, "d%d", i / 100); rmdir(path); }
    }
}

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "echo-tcp")) echo(0, atoi(argv[2]));
    else if (argc == 3 && !strcmp(argv[1], "echo-vsock")) echo(1, atoi(argv[2]));
    else if (argc == 2 && !strcmp(argv[1], "memory")) memory();
    else if (argc == 3 && !strcmp(argv[1], "spawn")) spawn(atoi(argv[2]));
    else if (argc == 4 && !strcmp(argv[1], "files")) files(argv[2], atoi(argv[3]));
    else return 2;
    return 0;
}

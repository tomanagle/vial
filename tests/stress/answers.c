/* Asks questions in many small pieces and waits for each answer, which only comes once every piece has arrived. Vial
 * and Linux gather small pieces for a moment (pkg/virtio/streams.blood, guest/kernel/patches/gather-small-writes.patch),
 * and the last ones may not stay behind, or come much later. Runs on the Mac and in containers.
 *
 *   answers serve PORT
 *   answers ask HOST PORT CONNECTIONS SECONDS [MOST]    MOST is how long half of the answers may take, in microseconds
 */
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include "pattern.h"

#define LARGEST 200000
#define ANSWERS 1000000

/* What a question starts with, and the answer to it. */
struct question { uint64_t seed; uint32_t size, answer; };

static double end;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int wrong, count; static uint64_t bytes, pieces; static float took[ANSWERS];
static struct addrinfo *where;

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static uint64_t next(uint64_t *state) { return mix(*state += 0x9e3779b97f4a7c15); }
static void fill(uint64_t seed, unsigned char *b, size_t n) { for (size_t i = 0; i < n; i++) b[i] = mix(seed ^ i >> 3) >> (i & 7) * 8; }

static void complain(const char *what, uint64_t a, uint64_t b) {
    pthread_mutex_lock(&lock);
    if (wrong++ < 20) printf("WRONG: %s (%llu, %llu)\n", what, (unsigned long long)a, (unsigned long long)b), fflush(stdout);
    pthread_mutex_unlock(&lock);
}

static int get(int fd, void *to, size_t n) {
    for (size_t done = 0; done < n;) { ssize_t k = recv(fd, (char *)to + done, n - done, 0); if (k <= 0) return 0; done += k; }
    return 1;
}

static int put(int fd, const void *from, size_t n) {
    for (size_t done = 0; done < n;) { ssize_t k = send(fd, (const char *)from + done, n - done, 0); if (k <= 0) return 0; done += k; }
    return 1;
}

static void set_up(int fd) {
    int one = 1; struct timeval most = { .tv_sec = 20 };
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &most, sizeof most);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &most, sizeof most);
}

static void *answer(void *p) {
    int fd = (int)(intptr_t)p, one = 1; struct question q; unsigned char *b = malloc(LARGEST), *want = malloc(LARGEST);
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    while (get(fd, &q, sizeof q) && q.size <= LARGEST && get(fd, b, q.size)) {
        fill(q.seed, want, q.size);
        struct question a = { q.seed, q.size, memcmp(b, want, q.size) ? 2 : 1 };
        if (!put(fd, &a, sizeof a)) break;
    }
    close(fd); free(b); free(want);
    return 0;
}

static int serve(const char *port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0), one = 1; struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(atoi(port)) };
#ifdef __APPLE__
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); /* Nobody else on the network has any business here. */
#endif
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (bind(fd, (void *)&a, sizeof a) || listen(fd, 128)) { perror("listen"); return 1; }
    printf("ready\n"); fflush(stdout);
    for (;;) { int s = accept(fd, 0, 0); pthread_t t; if (s < 0) continue; if (pthread_create(&t, 0, answer, (void *)(intptr_t)s)) close(s); else pthread_detach(t); }
}

static void *ask(void *p) {
    uint64_t state = mix((uint64_t)time(0) * 1000003 + (uintptr_t)p); unsigned char *b = malloc(sizeof(struct question) + LARGEST);
    while (now() < end) {
        int fd = socket(where->ai_family, SOCK_STREAM, 0); set_up(fd);
        if (connect(fd, where->ai_addr, where->ai_addrlen)) { complain("no connection", 0, 0); close(fd); usleep(100000); continue; }
        for (int n = 0; n < 200 && now() < end; n++) {
            struct question q = { next(&state), next(&state) % (1 << next(&state) % 18), 0 }, a = { 0 };
            size_t most = 1 + next(&state) % (1 << next(&state) % 13), all = sizeof q + q.size; uint64_t parts = 0;
            memcpy(b, &q, sizeof q); fill(q.seed, b + sizeof q, q.size);
            for (size_t done = 0, k; done < all; done += k, parts++) {
                k = 1 + next(&state) % most; if (k > all - done) k = all - done;
                if (!put(fd, b + done, k)) { complain("couldn't send, after and of", done, all); break; }
            }
            double asked = now();
            if (!get(fd, &a, sizeof a)) { complain("no answer to so many bytes in so many pieces", all, parts); break; }
            float us = (now() - asked) * 1e6;
            if (a.seed != q.seed || a.size != q.size || a.answer != 1) { complain("the wrong answer to so many bytes", all, a.answer); break; }
            pthread_mutex_lock(&lock); if (count < ANSWERS) took[count++] = us; bytes += all; pieces += parts; pthread_mutex_unlock(&lock);
            /* Most often it goes on at once, and sometimes after a while. */
            if (next(&state) % 8 == 0) usleep(next(&state) % 300);
        }
        close(fd);
    }
    free(b);
    return 0;
}

static int by_size(const void *a, const void *b) { float x = *(float *)a, y = *(float *)b; return (x > y) - (x < y); }

int main(int c, char **v) {
    signal(SIGPIPE, SIG_IGN);
    if (c == 3 && !strcmp(v[1], "serve")) return serve(v[2]);
    if (c < 6 || strcmp(v[1], "ask")) { fprintf(stderr, "answers serve PORT\nanswers ask HOST PORT CONNECTIONS SECONDS [MOST]\n"); return 2; }
    struct addrinfo h = { .ai_family = AF_INET, .ai_socktype = SOCK_STREAM };
    if (getaddrinfo(v[2], v[3], &h, &where)) { fprintf(stderr, "no %s\n", v[2]); return 2; }
    int n = atoi(v[4]); pthread_t t[64]; if (n > 64) n = 64;
    end = now() + atof(v[5]);
    for (int i = 0; i < n; i++) pthread_create(&t[i], 0, ask, (void *)(intptr_t)i);
    for (int i = 0; i < n; i++) pthread_join(t[i], 0);
    qsort(took, count, sizeof *took, by_size);
    float half = count ? took[count / 2] : 0;
    if (!count) complain("no answers at all", 0, 0);
    if (c > 6 && half > atof(v[6])) complain("half of the answers took longer than this, in microseconds", half, atoi(v[6]));
    printf("%d wrong, %.1f GB in %.1f million pieces, %d answers in %.0f us, 1 of 100 in %.0f us, at most %.0f us\n", wrong, bytes / 1e9, pieces / 1e6, count, half, count ? took[count / 100 * 99] : 0, count ? took[count - 1] : 0);
    return wrong != 0;
}

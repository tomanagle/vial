/* Sends data over many connections at once, both ways, and checks every byte and every end.
 *
 *   streams serve PORT
 *   streams ask HOST PORT CONNECTIONS SECONDS [SEED]
 *
 * What a byte has to be depends on its connection, its direction and its place, so data that's lost, doubled,
 * swapped or from somewhere else doesn't go unnoticed. Sizes, pauses and buffers are random, so that either side
 * is sometimes the slow one. Some connections break off halfway: then what arrived before still has to be right.
 * Linux also sends an urgent byte now and then. Whoever just reads doesn't get to see it, and everything around it
 * has to arrive. The Mac sends none: its own TCP loses a normal byte next to an urgent one in 1 of 12 connections.
 */
#include <errno.h>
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
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#include "pattern.h"

#define PIECE (256 << 10)

struct hello { uint64_t seed, up, down, breaks; };
struct verdict { uint64_t got, wrong, ended; };

/* One direction of a connection. */
struct way { int fd; uint64_t seed, size, state, done, wrong, first, ended; };

static uint64_t next(uint64_t *state) { return mix(*state += 0x9e3779b97f4a7c15); }
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

/* The bytes from `at` on. */
static void fill(uint64_t seed, uint64_t at, unsigned char *to, size_t n) {
    for (size_t i = 0; i < n;) {
        uint64_t word = mix(seed ^ mix((at + i) / 8)), skip = (at + i) % 8;
        size_t part = 8 - skip < n - i ? 8 - skip : n - i;
        memcpy(to + i, (char *)&word + skip, part);
        i += part;
    }
}

/* Mostly full speed, but sometimes one side is slow for a while. */
static void dawdle(uint64_t *state) { uint64_t r = next(state); if (r % 64 == 0) usleep((r >> 8) % 3000); }

/* Small pieces are as common as big ones. */
static size_t some(uint64_t *state, uint64_t most) {
    uint64_t r = next(state), n = 1 + (r >> 8) % ((uint64_t)1 << (r % 19));
    return n < most ? n : most;
}

static int all(int fd, void *data, size_t size, int sending) {
    for (size_t done = 0; done < size;) {
        ssize_t n = sending ? send(fd, (char *)data + done, size - done, 0) : recv(fd, (char *)data + done, size - done, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        done += n;
    }
    return 1;
}

static void *give(void *p) {
    struct way *w = p; unsigned char *b = malloc(PIECE);
#ifdef __APPLE__
    uint64_t urgent = w->size;
#else
    uint64_t urgent = next(&w->state) % 4 ? w->size : next(&w->state) % (w->size + 1);
#endif
    /* How many small pieces come next, one right after the other, and how large they get. */
    unsigned burst = 0, most = 1;
    while (w->done < w->size) {
        if (w->done >= urgent) { urgent = w->size; if (send(w->fd, "!", 1, MSG_OOB) != 1) break; }
        size_t n = w->size - w->done > (4 << 20) && next(&w->state) % 4 ? PIECE : some(&w->state, w->size - w->done);
        if (!burst && next(&w->state) % 16 == 0) { burst = 1 + next(&w->state) % 2000; most = 1 + next(&w->state) % 8000; }
        if (burst && (n = 1 + next(&w->state) % most) > w->size - w->done) n = w->size - w->done;
        fill(w->seed, w->done, b, n);
        if (!all(w->fd, b, n, 1)) break;
        w->done += n;
        if (burst) burst--; else dawdle(&w->state);
    }
    free(b);
    return 0;
}

static void *take(void *p) {
    struct way *w = p; unsigned char *b = malloc(PIECE), *want = malloc(PIECE);
    while (w->done < w->size) {
        uint64_t left = w->size - w->done;
        ssize_t n = recv(w->fd, b, next(&w->state) % 4 && left > PIECE ? PIECE : some(&w->state, left), 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { w->ended = 1; break; }
        fill(w->seed, w->done, want, n);
        if (memcmp(b, want, n)) {
            ssize_t i = 0;
            while (b[i] == want[i]) i++;
            if (!w->wrong++) w->first = w->done + i;
        }
        w->done += n;
        dawdle(&w->state);
    }
    free(b); free(want);
    return 0;
}

#ifdef __APPLE__
#include <netinet/tcp.h>
struct watched { int fd; struct way *up, *down; volatile int over; };

/* Tells what macOS knows about a connection when nothing has moved for a second. Afterwards it's too late to ask, and
   that tells a loss (re-sent) from a side that doesn't read (no room) and from one that has nothing to say. */
static void *watch(void *p) {
    struct watched *s = p; uint64_t last = 0; double since = now(), told = 0;
    while (!s->over) {
        usleep(20000);
        uint64_t moved = s->up->done + s->down->done;
        if (moved != last) { last = moved; since = now(); told = 0; continue; }
        if (now() - since < 1 + told) continue;
        struct tcp_connection_info i; socklen_t size = sizeof i;
        told++;
        if (getsockopt(s->fd, IPPROTO_TCP, TCP_CONNECTION_INFO, &i, &size)) continue;
        printf("quiet for %.0f s: %u bytes to send, room for %u there, %llu sent again, the next try after %u ms\n", told, i.tcpi_snd_sbbytes, i.tcpi_snd_wnd, (unsigned long long)i.tcpi_txretransmitbytes, i.tcpi_rto);
        fflush(stdout);
    }
    return 0;
}
#endif

static void set_up(int fd, uint64_t *state) {
    int one = 1, room = 4096 << next(state) % 6;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    /* When nothing moves for so long, it never will. */
    struct timeval most = { .tv_sec = 30 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &most, sizeof most);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &most, sizeof most);
    if (next(state) % 3 == 0) setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &room, sizeof room);
    if (next(state) % 3 == 0) setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &room, sizeof room);
}

static void *serve_one(void *p) {
    int fd = (int)(intptr_t)p; struct hello h; char more;
    if (all(fd, &h, sizeof h, 0)) {
        uint64_t state = h.seed ^ 3; set_up(fd, &state);
        struct way up = { fd, h.seed ^ 1, h.up, state ^ 5 }, down = { fd, h.seed ^ 2, h.down, state ^ 6 };
        pthread_t t; pthread_create(&t, 0, give, &down); take(&up);
        /* Once the client has everything, it says that it won't send more, and that has to arrive too. */
        pthread_join(t, 0);
        struct verdict v = { up.done, up.wrong, !up.ended && recv(fd, &more, 1, 0) == 0 };
        all(fd, &v, sizeof v, 1);
        if (up.wrong) printf("WRONG: byte %llu of %llu\n", (unsigned long long)up.first, (unsigned long long)h.up), fflush(stdout);
    }
    close(fd);
    return 0;
}

static int serve(const char *port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0), one = 1; struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(atoi(port)) };
#ifdef __APPLE__
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); /* Nobody else on the network has any business here. */
#endif
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (bind(fd, (void *)&a, sizeof a) || listen(fd, 512)) { perror("listen"); return 1; }
    printf("ready\n"); fflush(stdout);
    pthread_attr_t detached; pthread_attr_init(&detached); pthread_attr_setdetachstate(&detached, PTHREAD_CREATE_DETACHED);
    for (;;) { int s = accept(fd, 0, 0); pthread_t t; if (s >= 0 && pthread_create(&t, &detached, serve_one, (void *)(intptr_t)s)) close(s); }
}

static struct addrinfo *where; static double end; static uint64_t base;
static uint64_t bytes, wrong, count, broken; static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void complain(uint64_t seed, const char *what) {
    pthread_mutex_lock(&lock);
    if (wrong++ < 20) printf("WRONG: %s (connection %llx, %s)\n", what, (unsigned long long)seed, strerror(errno));
    pthread_mutex_unlock(&lock);
}

static void *ask_one(void *p) {
    uint64_t state = base ^ mix((uintptr_t)p + 1);
    while (now() < end) {
        struct hello h = { .seed = next(&state) };
        uint64_t most[] = { 200, 200 << 10, 8 << 20, 48 << 20 };
        h.up = next(&state) % most[next(&state) % 4]; h.down = next(&state) % most[next(&state) % 4]; h.breaks = next(&state) % 16 == 0;
        int fd = socket(where->ai_family, SOCK_STREAM, 0); errno = 0;
        set_up(fd, &state);
        if (connect(fd, where->ai_addr, where->ai_addrlen) || !all(fd, &h, sizeof h, 1)) { complain(h.seed, "no connection"); close(fd); usleep(100000); continue; }
        struct way up = { fd, h.seed ^ 1, h.breaks ? h.up / 2 : h.up, state ^ 7 }, down = { fd, h.seed ^ 2, h.breaks ? h.down / 2 : h.down, state ^ 8 };
        pthread_t t; pthread_create(&t, 0, give, &up);
#ifdef __APPLE__
        pthread_t w; struct watched seen = { fd, &up, &down, 0 }; pthread_create(&w, 0, watch, &seen);
#endif
        take(&down);
#ifdef __APPLE__
        int why = errno; seen.over = 1; pthread_join(w, 0); errno = why;
#endif
        if (h.breaks) {
            struct linger now = { 1, 0 }; pthread_join(t, 0); setsockopt(fd, SOL_SOCKET, SO_LINGER, &now, sizeof now);
            if (down.wrong) complain(h.seed, "bytes before a break");
        } else {
            struct verdict v = { 0 }; pthread_join(t, 0); shutdown(fd, SHUT_WR); char more;
            if (down.wrong) complain(h.seed, "bytes from there");
            else if (down.done != h.down || up.done != h.up) complain(h.seed, "it ended early");
            else if (!all(fd, &v, sizeof v, 0)) complain(h.seed, "no verdict");
            else if (v.got != h.up || v.wrong || !v.ended) {
                char what[200];
                snprintf(what, sizeof what, "bytes to there: %llu of %llu came, %llu times wrong ones, and %s", (unsigned long long)v.got, (unsigned long long)h.up, (unsigned long long)v.wrong, v.ended ? "the end" : "no end");
                complain(h.seed, what);
            }
            else if (recv(fd, &more, 1, 0) != 0) complain(h.seed, "no proper end");
        }
        close(fd);
        pthread_mutex_lock(&lock); bytes += up.done + down.done; count++; broken += h.breaks; pthread_mutex_unlock(&lock);
    }
    return 0;
}

int main(int n, char **v) {
    signal(SIGPIPE, SIG_IGN);
    if (n == 3 && !strcmp(v[1], "serve")) return serve(v[2]);
    if (n < 6) { fprintf(stderr, "streams serve PORT | streams ask HOST PORT CONNECTIONS SECONDS [SEED]\n"); return 2; }
    struct addrinfo want = { .ai_family = AF_INET, .ai_socktype = SOCK_STREAM };
    if (getaddrinfo(v[2], v[3], &want, &where)) { printf("WRONG: nobody knows %s\n", v[2]); return 1; }
    int threads = atoi(v[4]); pthread_t t[1024]; if (threads > 1024) threads = 1024;
    end = now() + atof(v[5]); base = n > 6 ? strtoull(v[6], 0, 0) : (uint64_t)time(0) * 1000003 + getpid();
    for (int i = 0; i < threads; i++) pthread_create(&t[i], 0, ask_one, (void *)(intptr_t)i);
    for (int i = 0; i < threads; i++) pthread_join(t[i], 0);
    printf("%llu wrong of %llu connections, %llu of which broke off, and %.1f GB (seed %llu)\n", (unsigned long long)wrong, (unsigned long long)count, (unsigned long long)broken, bytes / 1e9, (unsigned long long)base);
    return wrong || !count;
}

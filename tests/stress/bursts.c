/* Writes a lot of small pieces to TCP connections within this machine, and checks that every byte arrives, and
 * soon. Linux gathers such pieces for a moment (guest/kernel/patches/gather-small-writes.patch), and none may stay
 * behind:
 *
 *   - after the last piece, when nobody reads, answers or writes any more
 *   - when the reader has no room for a while, even if the news that it has some again gets lost
 *   - when packets get lost, which each side pretends
 *
 * It needs the right to filter packets (CAP_NET_ADMIN).
 *
 *   bursts SECONDS [MOST]    MOST is how long the last piece may take in half of the cases, in microseconds
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/filter.h>
#include <netinet/in.h>
#include <linux/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include "pattern.h"

#define THREADS 6
#define ROUNDS 1000000

static double end;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int wrong, lates;
static float late[ROUNDS];
static uint64_t bytes, full, closed, unlucky;

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static uint64_t next(uint64_t *state) { return mix(*state += 0x9e3779b97f4a7c15); }
static unsigned char byte(uint64_t seed, uint64_t at) { return mix(seed ^ at >> 3) >> (at & 7) * 8; }

static void complain(const char *what, uint64_t a, uint64_t b) {
    pthread_mutex_lock(&lock);
    if (wrong++ < 20) printf("WRONG: %s (%llu, %llu)\n", what, (unsigned long long)a, (unsigned long long)b), fflush(stdout);
    pthread_mutex_unlock(&lock);
}

static void die(const char *what) { perror(what); exit(2); }

/* The connection that this thread uses, and of how many packets each end doesn't notice one. */
static __thread int ends[2];
static __thread unsigned lost;

static struct tcp_info info(int fd) {
    struct tcp_info i = { 0 }; socklen_t size = sizeof i;
    if (getsockopt(fd, IPPROTO_TCP, TCP_INFO, &i, &size)) die("TCP_INFO");
    return i;
}

/* Why nothing comes any more. */
static void explain(void) {
    printf("  one of %u packets gets lost\n", lost);
    for (int e = 0; e < 2; e++) {
        struct tcp_info i = info(ends[e]); int there = 0, waits = 0;
        ioctl(ends[e], FIONREAD, &there); ioctl(ends[e], TIOCOUTQ, &waits);
        printf("  %s: state %u/%u, %d to read, %d to send of which %u unsent, room there %u and here %u, %u packets on the way, %u lost, "
               "tries %u, probes %u, backoff %u, waits %u ms for an answer, last sent %u ms ago, got data %u ms and an answer %u ms ago, %u sent again\n",
               e ? "reader" : "writer", i.tcpi_state, i.tcpi_ca_state, there, waits, i.tcpi_notsent_bytes, i.tcpi_snd_wnd, i.tcpi_rcv_space,
               i.tcpi_unacked, i.tcpi_lost, i.tcpi_retransmits, i.tcpi_probes, i.tcpi_backoff, i.tcpi_rto / 1000, i.tcpi_last_data_sent,
               i.tcpi_last_data_recv, i.tcpi_last_ack_recv, i.tcpi_total_retrans);
    }
    fflush(stdout);
}

/* From now on, this end doesn't notice one of `of` packets, whether it's data or an answer. */
static void lose(int fd, unsigned of) {
    struct sock_filter f[] = {
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, SKF_AD_OFF + SKF_AD_RANDOM),
        BPF_STMT(BPF_ALU | BPF_MOD | BPF_K, of),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, 0),
        BPF_STMT(BPF_RET | BPF_K, 0xffffffff),
    };
    struct sock_fprog p = { sizeof f / sizeof *f, f };
    if (setsockopt(fd, SOL_SOCKET, SO_ATTACH_FILTER, &p, sizeof p)) die("a filter");
}

static void lose_no_more(int fd) {
    int none = 0;
    if (setsockopt(fd, SOL_SOCKET, SO_DETACH_FILTER, &none, sizeof none)) die("no filter");
}

/* Waits until there's something to read. If the same packet got lost again and again, TCP waits for longer and longer
 * before it sends that once more, and may be right to say nothing for 20 seconds. So from then on nothing gets lost,
 * and the next time has to work. */
static int comes(int fd) {
    struct pollfd p = { fd, POLLIN };
    if (poll(&p, 1, 20000) == 1) return 1;
    if (!lost) return 0;
    lose_no_more(ends[0]); lose_no_more(ends[1]);
    unsigned waits = info(ends[0]).tcpi_rto / 1000;
    if (poll(&p, 1, waits + waits / 4 + 1000) != 1) return 0;
    __sync_fetch_and_add(&unlucky, 1);
    lost = 0;
    return 1;
}

static void connection(int s[2], int room, int queue) {
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t size = sizeof a; int l = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    if (room) setsockopt(l, SOL_SOCKET, SO_RCVBUF, &room, sizeof room);
    if (bind(l, (void *)&a, size) || listen(l, 1) || getsockname(l, (void *)&a, &size)) die("listen");
    s[0] = socket(AF_INET, SOCK_STREAM, 0);
    if (queue) setsockopt(s[0], SOL_SOCKET, SO_SNDBUF, &queue, sizeof queue);
    if (connect(s[0], (void *)&a, size) || (s[1] = accept(l, 0, 0)) < 0) die("connect");
    setsockopt(s[0], IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    close(l);
    ends[0] = s[0]; ends[1] = s[1]; lost = 0;
}

/* Reads `size` bytes and compares them. */
static void take(int fd, uint64_t seed, uint64_t *at, uint64_t size) {
    unsigned char b[65536];
    while (size) {
        if (!comes(fd)) { complain("nothing comes any more, after and before", *at, size); explain(); return; }
        ssize_t n = read(fd, b, size < sizeof b ? size : sizeof b);
        if (n <= 0) { complain("the end came early, after and before", *at, size); return; }
        for (ssize_t i = 0; i < n; i++) if (b[i] != byte(seed, *at + i)) { complain("a wrong byte", *at + i, b[i]); return; }
        *at += n; size -= n;
        __sync_fetch_and_add(&bytes, n);
    }
}

/* How many bytes to write at once. */
static size_t some(uint64_t *state, size_t most) { size_t n = 1 + next(state) % (1 << next(state) % 12); return n < most ? n : most; }

/* A burst, and then silence: all of it has to be there soon, although nobody reads. */
static void silence(uint64_t *state) {
    int s[2]; connection(s, 0, 0);
    uint64_t seed = next(state), sent = 0, got = 0; static __thread unsigned char b[65536];
    for (int round = 0; round < 50 && now() < end; round++) {
        size_t size = 1 + next(state) % 60000, done = 0;
        int writes = 0;
        for (size_t i = 0; i < size; i++) b[i] = byte(seed, sent + i);
        size_t most = 1 + next(state) % 4000;
        while (done < size && writes < 400) {
            size_t n = some(state, most); if (n > size - done) n = size - done;
            if (write(s[0], b + done, n) != (ssize_t)n) die("write");
            done += n; writes++;
        }
        double last = now(), waited; int there;
        sent += done;
        do { if (ioctl(s[1], FIONREAD, &there)) die("FIONREAD"); waited = now() - last; } while (there < (int)done && waited < 10);
        if (there < (int)done) complain("after 10 seconds, only this much has come, of", there, done);
        pthread_mutex_lock(&lock); if (lates < ROUNDS) late[lates++] = waited * 1e6; pthread_mutex_unlock(&lock);
        take(s[1], seed, &got, done);
    }
    close(s[0]); close(s[1]);
}

/* The reader takes breaks, until there's no more room. Packets get lost, or not. */
static void breaks(uint64_t *state) {
    int s[2]; connection(s, 2048 << next(state) % 7, next(state) % 2 ? 4096 << next(state) % 6 : 0);
    if (next(state) % 2) { lost = 10 + next(state) % 100; lose(s[0], lost); lose(s[1], lost); }
    uint64_t seed = next(state), sent = 0, got = 0; unsigned char b[4096];
    fcntl(s[0], F_SETFL, O_NONBLOCK);
    for (int round = 0; round < 20 && now() < end; round++) {
        size_t most = 1 + next(state) % 4000; ssize_t n = 0; int writes = next(state) % (1 << next(state) % 13);
        for (int i = 0; i < writes; i++) {
            size_t size = some(state, most);
            for (size_t j = 0; j < size; j++) b[j] = byte(seed, sent + j);
            if ((n = write(s[0], b, size)) < 0) break;
            sent += n;
        }
        if (n < 0 && errno != EAGAIN) die("write");
        if (n < 0) __sync_fetch_and_add(&full, 1);
        usleep(next(state) % 3000);
        /* Sometimes only a part, so that some is left over all the time. */
        take(s[1], seed, &got, next(state) % 2 ? sent - got : next(state) % (sent - got + 1));
    }
    take(s[1], seed, &got, sent - got);
    shutdown(s[0], SHUT_WR);
    char more;
    if (!comes(s[1]) || read(s[1], &more, 1) != 0) { complain("no proper end, after", got, 0); explain(); }
    close(s[0]); close(s[1]);
}

/* The reader's room ends exactly with a piece, and all of that has arrived. Then come a few more, which nothing but
 * the sender's own question can bring to the reader: the news that there's room again gets lost. */
static void question(uint64_t *state) {
    int s[2]; connection(s, 2048 << next(state) % 3, 0);
    uint64_t seed = next(state), sent = 0, got = 0; unsigned char b[65536];
    for (int left = 16 + next(state) % 3, one = 1; left; left--) {
        struct tcp_info i = info(s[0]);
        size_t size = (i.tcpi_bytes_acked - 1 + i.tcpi_snd_wnd - sent) / left;
        for (size_t i = 0; i < size; i++) b[i] = byte(seed, sent + i);
        if (size && write(s[0], b, size) != (ssize_t)size) die("write");
        sent += size;
        setsockopt(s[1], IPPROTO_TCP, TCP_QUICKACK, &one, sizeof one);
    }
    uint64_t before = sent;
    for (int i = 0; i < 3; i++, sent++) { b[0] = byte(seed, sent); if (write(s[0], b, 1) != 1) die("write"); }
    usleep(1000);
    struct tcp_info i = info(s[0]);
    if (!i.tcpi_snd_wnd && !i.tcpi_unacked && i.tcpi_notsent_bytes == 3) {
        __sync_fetch_and_add(&closed, 1);
        lose(s[0], 1);
        take(s[1], seed, &got, before);
        usleep(1000);
        lose_no_more(s[0]);
    }
    take(s[1], seed, &got, sent - got);
    close(s[0]); close(s[1]);
}

static void *work(void *p) {
    uint64_t state = mix((uint64_t)time(0) * 1000003 + (uintptr_t)p);
    void (*const all[])(uint64_t *) = { silence, breaks, question };
    while (now() < end) all[(uintptr_t)p % 3](&state);
    return 0;
}

static int by_size(const void *a, const void *b) { float x = *(float *)a, y = *(float *)b; return (x > y) - (x < y); }

int main(int c, char **v) {
    if (c < 2) { fprintf(stderr, "bursts SECONDS [MOST]\n"); return 2; }
    end = now() + atof(v[1]); pthread_t t[THREADS];
    for (uintptr_t i = 0; i < THREADS; i++) pthread_create(&t[i], 0, work, (void *)i);
    for (int i = 0; i < THREADS; i++) pthread_join(t[i], 0);
    qsort(late, lates, sizeof *late, by_size);
    float half = lates ? late[lates / 2] : 0;
    if (!lates || !full || !closed) complain("this didn't test everything", full, closed);
    if (c > 2 && half > atof(v[2])) complain("half of the last pieces took longer than this, in microseconds", half, atoi(v[2]));
    printf("%d wrong, %.1f GB, %d bursts, the last piece took %.0f us, 1 of 100 %.0f us, at most %.0f us, %llu times no room, %llu questions, %llu times bad luck\n", wrong, bytes / 1e9, lates, half, lates ? late[lates / 100 * 99] : 0, lates ? late[lates - 1] : 0, (unsigned long long)full, (unsigned long long)closed, (unsigned long long)unlucky);
    return wrong != 0;
}

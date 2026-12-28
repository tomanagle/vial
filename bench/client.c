// Measures an echo server from the Mac. The address is a TCP port on this Mac or a Unix socket's path.
// Usage: client ADDRESS MEGABYTES | client ADDRESS stop
#include <arpa/inet.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define PINGS 10000
static int fd;
static size_t total;

static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
static void die(const char *what) { perror(what); exit(1); }

static int dial(const char *address) {
    int one = 1, port = atoi(address), s = socket(port ? AF_INET : AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_in i = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    struct sockaddr_un u = {.sun_family = AF_UNIX};
    strlcpy(u.sun_path, address, sizeof u.sun_path);
    if (port) setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    // Unix sockets start with 8 KB buffers on macOS. TCP grows its own.
    int size = 1 << 20;
    if (!port) setsockopt(s, SOL_SOCKET, SO_SNDBUF, &size, sizeof size);
    if (!port) setsockopt(s, SOL_SOCKET, SO_RCVBUF, &size, sizeof size);
    if (connect(s, port ? (void *)&i : (void *)&u, port ? sizeof i : sizeof u)) die("connect");
    return s;
}

static void *writer(void *arg) {
    static char block[1 << 20];
    for (size_t sent = 0; sent < total;) {
        size_t want = total - sent < sizeof block ? total - sent : sizeof block;
        ssize_t n = write(fd, block, want);
        if (n <= 0) die("write");
        sent += n;
    }
    return arg;
}

static int order(const void *a, const void *b) { double x = *(double *)a, y = *(double *)b; return (x > y) - (x < y); }

int main(int argc, char **argv) {
    static double took[PINGS];
    static char block[1 << 20];
    if (argc != 3) return 2;
    fd = dial(argv[1]);
    if (!strcmp(argv[2], "stop")) return write(fd, "Q", 1) != 1;
    for (int i = 0; i < PINGS; i++) {
        double t = now();
        if (write(fd, "x", 1) != 1 || read(fd, block, 1) != 1) die("ping");
        took[i] = now() - t;
    }
    qsort(took, PINGS, sizeof *took, order);
    printf("net_rtt_us %.1f\nnet_rtt_p99_us %.1f\n", took[PINGS / 2] * 1e6, took[PINGS * 99 / 100] * 1e6);

    total = strtoull(argv[2], NULL, 10) << 20;
    pthread_t t;
    double start = now();
    pthread_create(&t, NULL, writer, NULL);
    for (size_t got = 0; got < total;) {
        ssize_t n = read(fd, block, sizeof block);
        if (n <= 0) die("read");
        got += n;
    }
    printf("net_echo_gbs %.2f\n", total / 1e9 / (now() - start));
    return 0;
}

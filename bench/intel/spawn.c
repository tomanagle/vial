// spawn N PROGRAM [ARGUMENT]...: starts a program N times, one after the other, and prints the middle time in
// milliseconds. It's a program for ARM, so that it takes the same time everywhere.
#define _GNU_SOURCE
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static int compare(const void *a, const void *b) {
    double d = *(double *)a - *(double *)b;
    return (d > 0) - (d < 0);
}

int main(int argc, char **argv) {
    int n = argc > 2 ? atoi(argv[1]) : 0;
    if (n < 1) return 2;
    double *times = malloc(n * sizeof *times);
    posix_spawn_file_actions_t files;
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_addopen(&files, 1, "/dev/null", O_WRONLY, 0);
    for (int i = 0; i < n; i++) {
        pid_t child;
        int status;
        double start = now();
        if (posix_spawnp(&child, argv[2], &files, NULL, argv + 2, environ) || waitpid(child, &status, 0) < 0 || status) {
            fprintf(stderr, "%s failed\n", argv[2]);
            return 1;
        }
        times[i] = now() - start;
    }
    qsort(times, n, sizeof *times, compare);
    printf("%.2f\n", times[n / 2]);
    return 0;
}

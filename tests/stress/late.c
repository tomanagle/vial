// late SECONDS MOST: has a program on each CPU sleep for 1 ms all the time, and measures how long it takes until
// that one runs again. Fails if one ever had to wait for more than MOST ms.
#define _GNU_SOURCE
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

#define CPUS 64

static double end, longest[CPUS];

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static void *stay(void *which) {
  long cpu = (long)which;
  cpu_set_t only;
  CPU_ZERO(&only);
  CPU_SET(cpu, &only);
  if (sched_setaffinity(0, sizeof only, &only)) {
    perror("sched_setaffinity");
    exit(1);
  }
  for (double before = now(), after; before < end; before = after) {
    struct timespec t = {0, 1000000};
    nanosleep(&t, 0);
    after = now();
    if (after - before - 1 > longest[cpu]) longest[cpu] = after - before - 1;
  }
  return 0;
}

int main(int count, char **args) {
  if (count != 3) return 2;
  long cpus = sysconf(_SC_NPROCESSORS_ONLN);
  if (cpus > CPUS) cpus = CPUS;
  pthread_t threads[CPUS];
  end = now() + atof(args[1]) * 1000;
  for (long n = 0; n < cpus; n++) {
    if (pthread_create(&threads[n], 0, stay, (void *)n)) return 2;
  }
  double most = 0;
  printf("%ld CPUs stood still for up to", cpus);
  for (long n = 0; n < cpus; n++) {
    pthread_join(threads[n], 0);
    printf(" %.0f", longest[n]);
    if (longest[n] > most) most = longest[n];
  }
  puts(" ms");
  return most > atof(args[2]);
}
